import Foundation
import os

private let logger = Logger(subsystem: "app.muxy", category: "NotificationSocketServer")

final class NotificationSocketServer: @unchecked Sendable {
    static let shared = NotificationSocketServer()

    private let socketPathProvider: @Sendable () -> String
    private let clientQueueProvider: @Sendable () -> DispatchQueue
    private var serverFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var shutdownWaiter: DispatchSemaphore?
    private let queue = DispatchQueue(label: "app.muxy.notificationSocket")
    private var openProjectHandlerStorage: (@Sendable (String) -> Void)?
    private var terminalControlHandlerStorage: (@Sendable (MuxySocketControlRequest) async -> MuxySocketControlResponse)?

    static var socketPath: String {
        MuxyFileStorage.appSupportDirectory()
            .appendingPathComponent("muxy.sock")
            .path
    }

    var openProjectHandler: (@Sendable (String) -> Void)? {
        get { queue.sync { openProjectHandlerStorage } }
        set { queue.sync { openProjectHandlerStorage = newValue } }
    }

    var terminalControlHandler: (@Sendable (MuxySocketControlRequest) async -> MuxySocketControlResponse)? {
        get { queue.sync { terminalControlHandlerStorage } }
        set { queue.sync { terminalControlHandlerStorage = newValue } }
    }

    convenience init() {
        self.init(
            socketPathProvider: { Self.socketPath },
            clientQueueProvider: { DispatchQueue(label: "app.muxy.notificationSocket.client") }
        )
    }

    init(socketPathProvider: @escaping @Sendable () -> String, clientQueueProvider: @escaping @Sendable () -> DispatchQueue) {
        self.socketPathProvider = socketPathProvider
        self.clientQueueProvider = clientQueueProvider
    }

    func start() {
        queue.async { [weak self] in
            self?.startListening()
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.cleanup()
        }
    }

    func stopSync() {
        let semaphore = DispatchSemaphore(value: 0)
        queue.async { [weak self] in
            guard let self else {
                semaphore.signal()
                return
            }

            guard self.acceptSource != nil else {
                semaphore.signal()
                return
            }

            self.shutdownWaiter = semaphore
            self.cleanup()
        }
        semaphore.wait()
    }

    private func startListening() {
        guard acceptSource == nil, serverFD < 0 else {
            logger.warning("Notification socket already running")
            return
        }

        let path = socketPathProvider()
        guard Self.isSocketPathValid(path) else {
            logger.error("Socket path too long")
            return
        }

        unlink(path)

        let listeningFD = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listeningFD >= 0 else {
            logger.error("Failed to create socket: \(String(cString: strerror(errno)))")
            return
        }
        serverFD = listeningFD

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            let bound = ptr.withMemoryRebound(to: CChar.self, capacity: 104) { $0 }
            _ = path.withCString { strncpy(bound, $0, 103) }
        }

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listeningFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            logger.error("Failed to bind socket: \(String(cString: strerror(errno)))")
            close(listeningFD)
            serverFD = -1
            return
        }

        guard chmod(path, mode_t(FilePermissions.privateFile)) == 0 else {
            logger.error("Failed to chmod socket: \(String(cString: strerror(errno)))")
            close(listeningFD)
            serverFD = -1
            unlink(path)
            return
        }

        guard listen(listeningFD, 5) == 0 else {
            logger.error("Failed to listen on socket: \(String(cString: strerror(errno)))")
            close(listeningFD)
            serverFD = -1
            return
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: listeningFD, queue: queue)
        source.setEventHandler { [weak self] in
            self?.acceptConnection()
        }
        source.setCancelHandler { [weak self] in
            guard let self else { return }
            close(listeningFD)
            if self.serverFD == listeningFD {
                self.serverFD = -1
                unlink(path)
            }
            self.acceptSource = nil
            self.shutdownWaiter?.signal()
            self.shutdownWaiter = nil
        }
        acceptSource = source
        source.resume()

        logger.info("Notification socket listening at \(path)")
    }

    private func acceptConnection() {
        let listeningFD = serverFD
        guard listeningFD >= 0 else { return }

        let clientFD = accept(listeningFD, nil, nil)
        guard clientFD >= 0 else { return }

        var noSigpipe: Int32 = 1
        guard setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigpipe, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            logger.warning("Failed to disable SIGPIPE for client socket: \(String(cString: strerror(errno)))")
            close(clientFD)
            return
        }

        let clientQueue = clientQueueProvider()
        clientQueue.async { [weak self] in
            self?.handleClient(clientFD)
        }
    }

    private static let maxMessageSize = 65536

    enum MessageKind: Equatable {
        case control
        case openProject(String)
        case notification(type: String, paneIDString: String?, title: String, body: String)
        case invalid
    }

    private func handleClient(_ fd: Int32) {
        defer { close(fd) }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let bytesRead = read(fd, &buffer, buffer.count)
            if bytesRead > 0 {
                data.append(contentsOf: buffer[0 ..< bytesRead])
                if data.count > Self.maxMessageSize {
                    logger.warning("Client exceeded max message size (\(Self.maxMessageSize) bytes), dropping")
                    return
                }

                while let newlineIndex = data.firstIndex(of: UInt8(ascii: "\n")) {
                    let line = data.prefix(upTo: newlineIndex)
                    data.removeSubrange(...newlineIndex)
                    processMessage(Data(line), to: fd)
                }
                continue
            }

            if bytesRead == 0 {
                if !data.isEmpty {
                    processMessage(data, to: fd)
                }
                return
            }

            if errno == EINTR {
                continue
            }

            logger.warning("Failed to read client socket: \(String(cString: strerror(errno)))")
            return
        }
    }

    private func processMessage(_ data: Data, to fd: Int32) {
        switch Self.classifyMessage(data) {
        case .control:
            processControlMessage(data, to: fd)
            return
        case let .openProject(path):
            var isDirectory: ObjCBool = false
            guard !path.isEmpty,
                  FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
                  isDirectory.boolValue
            else {
                logger.warning("Ignoring open-project for invalid path")
                return
            }
            logger.info("Received open-project request via socket")
            openProjectHandler?(path)
        case let .notification(type, paneIDString, title, body):
            DispatchQueue.main.async { [weak self] in
                self?.dispatchNotification(type: type, title: title, body: body, paneIDString: paneIDString)
            }
        case .invalid:
            logger.warning("Invalid message on notification socket: expected type|paneID|title|body")
            return
        }
    }

    static func classifyMessage(_ data: Data) -> MessageKind {
        guard let message = String(data: data, encoding: .utf8) else { return .invalid }
        let trimmed = message.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("{") {
            return .control
        }

        let prefix = "open-project|"
        if message.hasPrefix(prefix) {
            return .openProject(String(message.dropFirst(prefix.count)))
        }

        let parts = message.split(separator: "|", maxSplits: 3).map(String.init)
        guard parts.count >= 3 else { return .invalid }
        return .notification(
            type: parts[0],
            paneIDString: parts[1],
            title: parts[2].isEmpty ? "Task completed!" : parts[2],
            body: parts.count > 3 ? parts[3] : ""
        )
    }

    private func processControlMessage(_ data: Data, to fd: Int32) {
        guard let handler = terminalControlHandler else {
            writeControlResponse(.failure(error: .invalidRequestType), to: fd)
            return
        }

        do {
            let request = try MuxySocketControlProtocol.decode(data)
            let semaphore = DispatchSemaphore(value: 0)
            Task {
                let response = await handler(request)
                self.writeControlResponse(response, to: fd)
                semaphore.signal()
            }
            semaphore.wait()
        } catch let error as MuxySocketControlError {
            writeControlResponse(.failure(error: error), to: fd)
        } catch {
            writeControlResponse(.failure(error: .decodingFailed), to: fd)
        }
    }

    private func writeControlResponse(_ response: MuxySocketControlResponse, to fd: Int32) {
        do {
            var data = try MuxySocketControlProtocol.encodeResponse(response)
            data.append(UInt8(ascii: "\n"))
            try writeAll(data, to: fd)
        } catch {
            logger.error("Failed to encode control response: \(String(describing: error))")
        }
    }

    private func writeAll(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var remaining = rawBuffer.count
            var offset = 0

            while remaining > 0 {
                let bytesWritten = write(fd, baseAddress.advanced(by: offset), remaining)
                if bytesWritten > 0 {
                    remaining -= bytesWritten
                    offset += bytesWritten
                    continue
                }

                if bytesWritten < 0, errno == EINTR {
                    continue
                }

                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
    }

    private static func isSocketPathValid(_ path: String) -> Bool {
        let capacity = MemoryLayout.size(ofValue: sockaddr_un().sun_path)
        return path.utf8.count + 1 <= capacity
    }

    @MainActor
    private func dispatchNotification(type: String, title: String, body: String, paneIDString: String?) {
        guard let appState = NotificationStore.shared.appState else { return }

        let source = AIProviderRegistry.shared.notificationSource(for: type)

        if let paneIDString, let paneID = UUID(uuidString: paneIDString) {
            NotificationStore.shared.add(
                paneID: paneID,
                source: source,
                title: title,
                body: body,
                appState: appState
            )
            return
        }

        guard let projectID = appState.activeProjectID,
              let key = appState.activeWorktreeKey(for: projectID),
              let context = findFirstPaneContext(key: key, appState: appState)
        else { return }

        NotificationStore.shared.addWithContext(
            context: context,
            source: source,
            title: title,
            body: body,
            appState: appState
        )
    }

    @MainActor
    private func findFirstPaneContext(
        key: WorktreeKey,
        appState: AppState
    ) -> NavigationContext? {
        guard let root = appState.workspaceRoots[key] else { return nil }
        for area in root.allAreas() {
            for tab in area.tabs {
                guard tab.content.pane != nil else { continue }
                let path = NotificationStore.shared.worktreeStore?.worktree(
                    projectID: key.projectID,
                    worktreeID: key.worktreeID
                )?.path ?? area.projectPath
                return NavigationContext(
                    projectID: key.projectID,
                    worktreeID: key.worktreeID,
                    worktreePath: path,
                    areaID: area.id,
                    tabID: tab.id
                )
            }
        }
        return nil
    }

    private func cleanup() {
        acceptSource?.cancel()
    }
}
