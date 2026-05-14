import Foundation
import Testing

@testable import Muxy

@Suite("NotificationSocketServerParsing")
struct NotificationSocketServerParsingTests {
    private func makeServer(socketPath: String) -> NotificationSocketServer {
        NotificationSocketServer(socketPathProvider: { socketPath }, clientQueueProvider: {
            DispatchQueue(label: "app.muxy.notificationSocket.client.test")
        })
    }

    private func makeSocketClient(socketPath: String) throws -> Int32 {
        let deadline = Date().addingTimeInterval(2)

        while Date() < deadline {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            #expect(fd >= 0)

            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
                let bound = ptr.withMemoryRebound(to: CChar.self, capacity: 104) { $0 }
                _ = socketPath.withCString { strncpy(bound, $0, 103) }
            }

            let result = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }

            if result == 0 {
                var timeout = timeval(tv_sec: 2, tv_usec: 0)
                setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
                return fd
            }

            close(fd)
            Thread.sleep(forTimeInterval: 0.02)
        }

        throw NSError(domain: NSPOSIXErrorDomain, code: Int(ECONNREFUSED))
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

    private func readLine(from fd: Int32) throws -> String {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 256)

        while true {
            let bytesRead = read(fd, &buffer, buffer.count)
            if bytesRead > 0 {
                data.append(contentsOf: buffer[0 ..< bytesRead])
                if let newlineIndex = data.firstIndex(of: UInt8(ascii: "\n")) {
                    return String(decoding: data.prefix(upTo: newlineIndex), as: UTF8.self)
                }
                continue
            }

            if bytesRead == 0 {
                break
            }

            if errno == EINTR {
                continue
            }

            if errno == EAGAIN || errno == EWOULDBLOCK {
                break
            }

            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        throw NSError(domain: NSPOSIXErrorDomain, code: Int(ETIMEDOUT))
    }

    @Test("classifies JSON control and legacy payloads")
    func classification() {
        #expect(NotificationSocketServer.classifyMessage(Data("  {\"type\":\"terminal.close\"}".utf8)) == .control)

        switch NotificationSocketServer.classifyMessage(Data("open-project|/tmp".utf8)) {
        case let .openProject(path):
            #expect(path == "/tmp")
        default:
            Issue.record("expected open-project classification")
        }

        switch NotificationSocketServer.classifyMessage(Data("info|pane|title|body".utf8)) {
        case let .notification(type, paneIDString, title, body):
            #expect(type == "info")
            #expect(paneIDString == "pane")
            #expect(title == "title")
            #expect(body == "body")
        default:
            Issue.record("expected notification classification")
        }
    }

    @Test("writes a response before EOF for JSON control requests")
    func respondsBeforeEOF() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let socketPath = tempDir.appendingPathComponent("muxy.sock").path
        let server = makeServer(socketPath: socketPath)
        defer { server.stopSync() }

        server.terminalControlHandler = { _ in .success() }
        server.start()

        let socketURL = URL(fileURLWithPath: socketPath)
        let deadline = Date().addingTimeInterval(2)
        while !FileManager.default.fileExists(atPath: socketURL.path) && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        #expect(FileManager.default.fileExists(atPath: socketURL.path))

        let fd = try makeSocketClient(socketPath: socketPath)
        defer { close(fd) }

        try writeAll(Data("{\"type\":\"terminal.close\",\"paneID\":\"11111111-1111-1111-1111-111111111111\"}\n".utf8), to: fd)
        let response = try readLine(from: fd)
        let json = try JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any]
        #expect(json?["ok"] as? Bool == true)
    }

    @Test("responds to JSON control without trailing newline")
    func respondsWithoutTrailingNewline() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let socketPath = tempDir.appendingPathComponent("muxy.sock").path
        let server = makeServer(socketPath: socketPath)
        defer { server.stopSync() }

        server.terminalControlHandler = { request in
            switch request {
            case .terminalClose:
                return .success(id: "close-1")
            case .terminalCreate:
                return .failure(id: "create-1", error: .invalidRequestType)
            }
        }
        server.start()

        let socketURL = URL(fileURLWithPath: socketPath)
        let deadline = Date().addingTimeInterval(2)
        while !FileManager.default.fileExists(atPath: socketURL.path) && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        #expect(FileManager.default.fileExists(atPath: socketURL.path))

        let fd = try makeSocketClient(socketPath: socketPath)
        defer { close(fd) }

        try writeAll(Data("{\"type\":\"terminal.close\",\"paneID\":\"11111111-1111-1111-1111-111111111111\"}".utf8), to: fd)
        shutdown(fd, SHUT_WR)
        let response = try readLine(from: fd)
        let json = try JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any]
        #expect(json?["id"] as? String == "close-1")
        #expect(json?["ok"] as? Bool == true)
    }

    @Test("preserves order for multiple control requests on one connection")
    func multipleControlRequestsPreserveOrder() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let socketPath = tempDir.appendingPathComponent("muxy.sock").path
        let server = makeServer(socketPath: socketPath)
        defer { server.stopSync() }

        server.terminalControlHandler = { request in
            switch request {
            case let .terminalClose(close):
                return .success(id: close.id)
            case let .terminalCreate(create):
                return .success(id: create.id)
            }
        }
        server.start()

        let socketURL = URL(fileURLWithPath: socketPath)
        let deadline = Date().addingTimeInterval(2)
        while !FileManager.default.fileExists(atPath: socketURL.path) && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        #expect(FileManager.default.fileExists(atPath: socketURL.path))

        let fd = try makeSocketClient(socketPath: socketPath)
        defer { close(fd) }

        let cwd = FileManager.default.temporaryDirectory.path
        let first = "{\"type\":\"terminal.close\",\"id\":\"one\",\"paneID\":\"11111111-1111-1111-1111-111111111111\"}\n"
        let second = "{\"type\":\"terminal.create\",\"id\":\"two\",\"title\":\"Shell\",\"command\":\"zsh\",\"cwd\":\"\(cwd)\"}\n"
        try writeAll(Data((first + second).utf8), to: fd)

        let firstResponse = try readLine(from: fd)
        let secondResponse = try readLine(from: fd)
        let firstJSON = try JSONSerialization.jsonObject(with: Data(firstResponse.utf8)) as? [String: Any]
        let secondJSON = try JSONSerialization.jsonObject(with: Data(secondResponse.utf8)) as? [String: Any]
        #expect(firstJSON?["id"] as? String == "one")
        #expect(secondJSON?["id"] as? String == "two")
        #expect(firstJSON?["ok"] as? Bool == true)
        #expect(secondJSON?["ok"] as? Bool == true)
    }

    @Test("stopSync fully closes and allows restart on same path")
    func stopSyncClosesAndRestarts() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let socketPath = tempDir.appendingPathComponent("muxy.sock").path
        let server = makeServer(socketPath: socketPath)

        server.start()
        let socketURL = URL(fileURLWithPath: socketPath)
        let deadline = Date().addingTimeInterval(2)
        while !FileManager.default.fileExists(atPath: socketURL.path) && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        #expect(FileManager.default.fileExists(atPath: socketURL.path))

        server.stopSync()
        #expect(!FileManager.default.fileExists(atPath: socketURL.path))

        server.start()
        let restartDeadline = Date().addingTimeInterval(2)
        while !FileManager.default.fileExists(atPath: socketURL.path) && Date() < restartDeadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        #expect(FileManager.default.fileExists(atPath: socketURL.path))

        server.stopSync()
        #expect(!FileManager.default.fileExists(atPath: socketURL.path))
    }

    @Test("stopSync is safe before start")
    func stopSyncBeforeStart() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let server = makeServer(socketPath: tempDir.appendingPathComponent("muxy.sock").path)
        server.stopSync()
    }

    @Test("stopSync is idempotent after stop")
    func stopSyncIsIdempotent() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let socketPath = tempDir.appendingPathComponent("muxy.sock").path
        let server = makeServer(socketPath: socketPath)
        server.start()

        let socketURL = URL(fileURLWithPath: socketPath)
        let deadline = Date().addingTimeInterval(2)
        while !FileManager.default.fileExists(atPath: socketURL.path) && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        #expect(FileManager.default.fileExists(atPath: socketURL.path))

        server.stopSync()
        #expect(!FileManager.default.fileExists(atPath: socketURL.path))
        server.stopSync()
        #expect(!FileManager.default.fileExists(atPath: socketURL.path))
    }

    @Test("accepts legacy open-project without trailing newline")
    func openProjectWithoutTrailingNewline() {
        switch NotificationSocketServer.classifyMessage(Data("open-project|/tmp".utf8)) {
        case let .openProject(path):
            #expect(path == "/tmp")
        default:
            Issue.record("expected open-project payload")
        }
    }

    @Test("accepts legacy notification payload without trailing newline")
    func notificationWithoutTrailingNewline() {
        switch NotificationSocketServer.classifyMessage(Data("info|pane|title|body".utf8)) {
        case .notification:
            break
        default:
            Issue.record("expected notification payload")
        }
    }
}
