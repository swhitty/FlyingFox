//
//  HTTPServerTests.swift
//  FlyingFox
//
//  Created by Simon Whitty on 22/02/2022.
//  Copyright © 2022 Simon Whitty. All rights reserved.
//
//  Distributed under the permissive MIT license
//  Get the latest version from here:
//
//  https://github.com/swhitty/FlyingFox
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to deal
//  in the Software without restriction, including without limitation the rights
//  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//  copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in all
//  copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
//  SOFTWARE.
//

@testable import FlyingFox
@testable import FlyingSocks
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
#if !canImport(Darwin)
import Synchronization
#endif

actor HTTPServerTests {

    private var stopServer: HTTPServer?

    func startServerWithPort(_ server: HTTPServer, preferConnectionsDiscarding: Bool = true) async throws -> UInt16 {
        self.stopServer = server
        _ = Task {
            try await HTTPServer.$preferConnectionsDiscarding.withValue(preferConnectionsDiscarding) {
                try await server.run()
            }
        }
        return try await server.waitForListeningPort()
    }

    @discardableResult
    func startServer(_ server: HTTPServer) async throws -> Task<Void, any Error> {
        self.stopServer = server
        let task = Task { try await server.run() }
        try await server.waitUntilListening()
        return task
    }

    /// Polls until `condition` is true, failing after `timeout` so a test can't hang.
    func waitUntil(timeout: TimeInterval = 5, _ condition: () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while await !condition() {
            guard Date() < deadline else {
                throw SocketError.makeTaskTimeout(seconds: timeout)
            }
            try await Task.sleep(seconds: 0.001)
        }
    }

    deinit {
        Task { [stopServer] in await stopServer?.stop(timeout: 0) }
    }

    @Test
    func throwsError_WhenAlreadyStarted() async throws {
        let server = HTTPServer.make()
        try await startServer(server)

        await #expect(throws: SocketError.unsupportedAddress) {
            try await server.run()
        }
    }

    @Test
    func waitsUntilListening() async throws {
        let server = HTTPServer.make()
        let task = Task { try await server.waitUntilListening() }
        try await Task.sleep(seconds: 0.1)

        try await startServer(server)

        await #expect(throws: Never.self) {
            try await task.result.get()
        }
    }

    @Test
    func throwsError_WhenSocketAlreadyListening() async throws {
        // a port the system picks, so a second run of the suite on the same machine can't take it first
        let socket = try await HTTPServer.make(port: 0).makeSocketAndListen()
        defer { try! socket.close() }
        let port: UInt16
        switch try socket.sockname() {
        case let .ip4(_, port: taken), let .ip6(_, port: taken):
            port = taken
        case .unix:
            Issue.record("expected a port")
            return
        }
        let server = HTTPServer.make(port: port)

        await #expect(throws: SocketError.self) {
            try await server.run()
        }
//        await AsyncAssertThrowsError(try await server.run(), of: SocketError.self) {
//            XCTAssertTrue(
//                $0.errorDescription?.contains("Address already in use") == true
//            )
//        }
    }

    @Test
    func restarts_AfterStopped() async throws {
        let server = HTTPServer.make()
        await server.appendRoute("/fish") { _ in HTTPResponse(statusCode: .ok) }
        let first = try await startServer(server)

        await server.stop()
        await #expect(throws: SocketError.disconnected) {
            try await first.value
        }
        #expect(await server.isListening == false)

        let port = try await startServerWithPort(server)
        let request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/fish")!)
        let (_, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
    }

    @Test
    func stop_ThrowsDisconnected_WhenCalledAsSoonAsListening() async throws {
        // stop() can close the listening socket before the listener suspends on accept(),
        // and stop(timeout: 0) cancels the server task, yet run() should still end disconnected
        for _ in 0..<50 {
            let server = HTTPServer.make(address: .loopback(port: 0))
            let task = try await startServer(server)

            await server.stop()
            await #expect(throws: SocketError.disconnected) {
                try await task.value
            }
            #expect(await server.isListening == false)
        }
    }

    @Test
    func taskCanBeCancelled_AsSoonAsListening() async throws {
        for _ in 0..<50 {
            let server = HTTPServer.make(address: .loopback(port: 0))
            let task = try await startServer(server)

            task.cancel()
            await #expect(throws: CancellationError.self) {
                try await task.value
            }
            #expect(await server.isListening == false)
        }
    }

    @Test
    func taskCanBeCancelled_WithoutLoggingAnError() async throws {
        let logger = ErrorRecordingLogger()
        let server = HTTPServer.make(address: .loopback(port: 0), logger: logger)
        let task = try await startServer(server)

        task.cancel()
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
        #expect(logger.errors == [])
    }

    @Test
    func taskCanBeCancelled() async throws {
        let server = HTTPServer.make()
        let task = try await startServer(server)

        task.cancel()

        await #expect(throws: (any Error).self) {
            try await task.value
        }
    }

    @Test
    func stop_ReturnsBeforeTimeout_WhenServerIsIdle() async throws {
        let server = HTTPServer.make()
        let task = try await startServer(server)
        // wait for the accept loop to suspend on the listening socket
        let listening = try #require(await server.state?.socket)
        try await listening.waitUntilSuspended()

        // A busy machine can take seconds to stop, so the timeout is long enough that
        // only a hang reaches it. The server task ends with disconnected either way,
        // so the time shows stop finished by itself rather than by cancelling it.
        let start = Date()
        await server.stop(timeout: 60)
        #expect(Date().timeIntervalSince(start) < 30)

        await #expect(throws: SocketError.disconnected) {
            try await task.value
        }
    }

    @Test
    func stop_LeavesListeningSocketOpen_WhileTheListenerIsUsingIt() async throws {
        // The listener is between accept() and waiting for the next connection when the server
        // stops. A descriptor closed now could be reused before the listener calls accept() again.
        let pool = ListenerHoldingPool()
        let server = HTTPServer(address: .loopback(port: 0), pool: pool, logger: .disabled)
        let task = try await startServer(server)
        let address = try #require(await server.listeningAddress)
        for await _ in pool.listenerHeld { break }

        await server.stop()

        #expect(pool.listenerAddressWhenReleased == address)
        await #expect(throws: SocketError.disconnected) {
            try await task.value
        }
    }

    @Test
    func stop_ReturnsBeforeTimeout_WhenTheListenerIsNotWaiting() async throws {
        // the listener is between accept() and waiting, with nothing in the pool to wake
        let pool = ListenerHoldingPool()
        let server = HTTPServer(address: .loopback(port: 0), pool: pool, logger: .disabled)
        let task = try await startServer(server)
        for await _ in pool.listenerHeld { break }

        let start = Date()
        await server.stop(timeout: 60)
        #expect(Date().timeIntervalSince(start) < 30)

        await #expect(throws: SocketError.disconnected) {
            try await task.value
        }
    }

    @Test
    func stop_StopsAccepting_WhenConnectionsAreWaiting() async throws {
        // Connections that arrive before the listener next waits are ready for accept(). The
        // one accepted as the server stops is handled, and no more are accepted.
        let pool = ListenerHoldingPool()
        let server = try HTTPServer(address: .inet(ip4: "127.0.0.1", port: 0), timeout: 60, pool: pool, logger: .disabled)
        await server.appendRoute("*") { _ in .make(statusCode: .accepted) }
        let task = try await startServer(server)
        let port = try await server.waitForListeningPort()
        for await _ in pool.listenerHeld { break }
        let socket1 = try await AsyncSocket.connected(to: .inet(ip4: "127.0.0.1", port: port))
        let socket2 = try await AsyncSocket.connected(to: .inet(ip4: "127.0.0.1", port: port))
        try await socket1.writeRequest(.make(headers: [.connection: "close"]))
        try await socket2.writeRequest(.make(headers: [.connection: "close"]))

        let start = Date()
        await server.stop(timeout: 60)
        #expect(Date().timeIntervalSince(start) < 30)

        #expect(try await socket1.readResponse().statusCode == .accepted)
        await #expect(throws: (any Error).self) {
            try await socket2.readResponse()
        }
        await #expect(throws: SocketError.disconnected) {
            try await task.value
        }
        try? await socket1.close()
        try? await socket2.close()
    }

    @Test
    func stop_ClosesListeningSocket() async throws {
        let tempFile = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString.prefix(8)).sock")
        let address = sockaddr_un.unix(path: tempFile.path)
        try? Socket.unlink(address)
        defer { try? Socket.unlink(address) }
        let server = HTTPServer.make(address: address)
        try await startServer(server)

        await server.stop()

        // An open listening socket would still queue the connection. A process forked by an
        // exit test can hold a copy of the socket open for a moment.
        try await waitUntil {
            guard let socket = try? await AsyncSocket.connected(to: address) else { return true }
            try? await socket.close()
            return false
        }
    }

    @Test
    func taskCanBeCancelled_AfterServerIsStopped() async throws {
        let server = HTTPServer.make()
        let task = try await startServer(server)

        await server.stop()
        task.cancel()

        await #expect(throws: (any Error).self) {
            try await task.value
        }
    }

    @Test
    func requests_AreMatchedToHandlers_ViaRoute() async throws {
        let server = HTTPServer.make()

        await server.appendRoute("/accepted") { _ in
            HTTPResponse.make(statusCode: .accepted)
        }
        await server.appendRoute("/gone") { _ in
            HTTPResponse.make(statusCode: .gone)
        }

        var response = await server.handleRequest(.make(method: .GET, path: "/accepted"))
        #expect(
            response.statusCode == .accepted
        )

        response = await server.handleRequest(.make(method: .GET, path: "/gone"))
        #expect(
            response.statusCode == .gone
        )
    }

    @Test
    func unmatchedRequests_Return404() async throws {
        let server = HTTPServer.make()

        let response = await server.handleRequest(.make(method: .GET, path: "/accepted"))
        #expect(
            response.statusCode == .notFound
        )
    }

    @Test
    func connections_AreHandled_DiscardingTaskGroup() async throws {
        let server = HTTPServer.make()
        let port = try await startServerWithPort(server, preferConnectionsDiscarding: true)

        let request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)")!)
        let (_, response) = try await URLSession.shared.data(for: request)

        #expect(
            (response as? HTTPURLResponse)?.statusCode == 404
        )
    }

    @Test
    func requests_larger_than_shared_buffer() async throws {
        // given
        let server = HTTPServer.make(sharedRequestReplaySize: 100)
        let port = try await startServerWithPort(server, preferConnectionsDiscarding: true)

        await server.appendRoute("/fish") { req in
            let count = try await req.bodyData.count
            return HTTPResponse(statusCode: .ok, body: "\(count) bytes".data(using: .utf8)!)
        }

        // when
        var request = URLRequest(url: URL(string: "http://localhost:\(port)/fish")!)
        request.httpMethod = "POST"
        request.httpBody = Data(repeating: 0x0, count: 200)
        let (body, _) = try await URLSession.shared.data(for: request)

        // then
        #expect(
            String(data: body, encoding: .utf8) == "200 bytes"
        )
    }

    @Test
    func connections_AreHandled_FallbackTaskGroup() async throws {
        let server = HTTPServer.make()
        let port = try await startServerWithPort(server, preferConnectionsDiscarding: false)

        let request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)")!)
        let (_, response) = try await URLSession.shared.data(for: request)

        #expect(
            (response as? HTTPURLResponse)?.statusCode == 404
        )
    }

    @Test
    func handlerErrors_Return500() async throws {
        let server = HTTPServer.make() { _ in
            throw SocketError.disconnected
        }

        let response = await server.handleRequest(.make(method: .GET, path: "/accepted"))
        #expect(
            response.statusCode == .internalServerError
        )
    }

    @Test
    func handlerTimeout_Returns500() async throws {
        // The handler can only finish by being cancelled at the timeout. A fixed sleep raced the
        // deadline, which a busy executor can deliver long after the handler's sleep has ended.
        let server = HTTPServer.make(timeout: 0.1) { _ in
            try await Task.sleepUntilCancelled()
            return HTTPResponse.make(statusCode: .accepted)
        }

        let response = await server.handleRequest(.make(method: .GET, path: "/accepted"))
        #expect(
            response.statusCode == .internalServerError
        )
    }

    // RFC 9110 §9.3.2 — the response to HEAD has the header fields of the response to GET, and no content.
    @Test(arguments: [
        ("/small", "Content-Length: 5", "Hello"),
        ("/large", "Content-Length: 5000", String(repeating: "A", count: 5000)),
        ("/chunked", "Transfer-Encoding: chunked", "05\r\nHello\r\n0\r\n\r\n")
    ])
    func headRequest_ReturnsHeadersOfGetRequest_WithoutBody(path: String, header: String, body: String) async throws {
        let server = HTTPServer.make()
        let headers: HTTPHeaders = [.date: "Sun, 06 Nov 1994 08:49:37 GMT"]
        await server.appendRoute("/small") { _ in .make(headers: headers, body: Data("Hello".utf8)) }
        await server.appendRoute("/large") { _ in .make(headers: headers, body: Data(repeating: .ascii("A"), count: 5000)) }
        await server.appendRoute("/chunked") { _ in .makeChunked(headers: headers, body: Data("Hello".utf8)) }
        let port = try await startServerWithPort(server)
        let socket = try await AsyncSocket.connected(to: .inet(ip4: "127.0.0.1", port: port))

        try await socket.writeString("HEAD \(path) HTTP/1.1\r\n\r\nGET \(path) HTTP/1.1\r\nConnection: close\r\n\r\n")

        let fields = [header, "Date: Sun, 06 Nov 1994 08:49:37 GMT"].sorted().joined(separator: "\r\n")
        let head = "HTTP/1.1 200 OK\r\n\(fields)\r\n\r\n"
        let expected = head + head + body
        #expect(try await socket.readString(length: expected.utf8.count) == expected)
        await #expect(throws: SocketError.disconnected) {
            try await socket.read()
        }
        try? await socket.close()
    }

    @Test
    func unhandledRequest_ResponseIncludesDateHeader() async throws {
        let server = HTTPServer.make()
        let port = try await startServerWithPort(server)

        let socket = try await AsyncSocket.connected(to: .inet(ip4: "127.0.0.1", port: port))

        try await socket.writeRequest(.make("/missing"))
        let response = try await socket.readResponse()
        #expect(response.statusCode == .notFound)
        #expect(Self.isIMFFixdate(response.headers[.date]))
        try? await socket.close()
    }

    @Test
    func handlerError_ResponseIncludesDateHeader() async throws {
        let server = HTTPServer.make() { _ in
            throw SocketError.disconnected
        }
        let port = try await startServerWithPort(server)

        let socket = try await AsyncSocket.connected(to: .inet(ip4: "127.0.0.1", port: port))

        try await socket.writeRequest(.make("/error"))
        let response = try await socket.readResponse()
        #expect(response.statusCode == .internalServerError)
        #expect(Self.isIMFFixdate(response.headers[.date]))
        try? await socket.close()
    }

    @Test
    func handlerTimeout_ResponseIncludesDateHeader() async throws {
        let server = HTTPServer.make(timeout: 0.1) { _ in
            try await Task.sleep(seconds: 1)
            return HTTPResponse.make(statusCode: .accepted)
        }
        let port = try await startServerWithPort(server)

        let socket = try await AsyncSocket.connected(to: .inet(ip4: "127.0.0.1", port: port))

        try await socket.writeRequest(.make("/slow"))
        let response = try await socket.readResponse()
        #expect(response.statusCode == .internalServerError)
        #expect(Self.isIMFFixdate(response.headers[.date]))
        try? await socket.close()
    }

    @Test
    func proxyHandler_ReturnsWholeBody_WhenUpstreamResponseIsCompressed() async throws {
        // "fish & chips " repeated 20 times, compressed with gzip to 36 bytes
        let gzip = Data(base64Encoded: "H4sIAAAAAAAA/0vLLM5QUFNIzsgsKFZIG5kcACUw/icEAQAA")!
        let upstream = HTTPServer.make { _ in
            HTTPResponse(statusCode: .ok, headers: [.contentEncoding: "gzip"], body: gzip)
        }
        let proxy = try await HTTPServer.make(
            handler: .proxy(via: "http://127.0.0.1:\(startServerWithPort(upstream))")
        )
        let port = try await startServerWithPort(proxy)

        let request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/menu")!)
        let (body, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: body, as: UTF8.self) == String(repeating: "fish & chips ", count: 20))

        // the actor stops only the last server started
        await upstream.stop(timeout: 0)
    }

    @Test
    func tunnelHandlerReturns_ServerClosesConnection() async throws {
        let server = HTTPServer.make { _ in
            HTTPResponse(tunnel: ByeTunnelHandler())
        }
        let port = try await startServerWithPort(server)

        let socket = try await AsyncSocket.connected(to: .inet(ip4: "127.0.0.1", port: port))
        try await socket.writeString("CONNECT example:17221 HTTP/1.1\r\nHost: example:17221\r\n\r\n")

        // reads until the server closes the connection
        var received = [UInt8]()
        do {
            while true {
                received += try await socket.read(atMost: 1024)
            }
        } catch SocketError.disconnected {
        }
        let response = String(decoding: received, as: UTF8.self)
        #expect(response.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(response.hasSuffix("\r\n\r\nbye"))
        try? await socket.close()
    }

    static func isIMFFixdate(_ value: String?) -> Bool {
        guard let value else { return false }
        let pattern = #"^(Mon|Tue|Wed|Thu|Fri|Sat|Sun), \d{2} (Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) \d{4} \d{2}:\d{2}:\d{2} GMT$"#
        return value.range(of: pattern, options: .regularExpression) != nil
    }

    @Test
    func keepAlive_IsAddedToResponses() async throws {
        let server = HTTPServer.make()

        var response = await server.handleRequest(
            .make(method: .GET, path: "/accepted", headers: [.connection: "keep-alive"])
        )
        #expect(
            response.shouldKeepAlive
        )

        response = await server.handleRequest(
            .make(method: .GET, path: "/accepted")
        )
        #expect(
            !response.shouldKeepAlive
        )
    }

#if canImport(Darwin)
    @Test
    func server_ReturnsWebSocketFramesToURLSession() async throws {
        try await Task.sleep(seconds: 0.3)
        let server = HTTPServer.make(address: .loopback(port: 0))
        await server.appendRoute("GET /socket", to: .webSocket(EchoWSMessageHandler()))
        let port = try await startServerWithPort(server)

        let wsTask = URLSession.shared.webSocketTask(with: URL(string: "ws://localhost:\(port)/socket")!)
        wsTask.resume()
        try await wsTask.send(.string("Hello"))
        #expect(try await wsTask.receive() == .string("Hello"))
    }

    @Test
    func server_ReturnsWebSocketFramesToURLSession_16BitMessage() async throws {
        let server = HTTPServer.make(address: .loopback(port: 0))
        await server.appendRoute("GET /socket", to: .webSocket(EchoWSMessageHandler()))
        let port = try await startServerWithPort(server)

        let wsTask = URLSession.shared.webSocketTask(with: URL(string: "ws://localhost:\(port)/socket")!)
        wsTask.resume()
        let text = String(String(repeating: "A", count: 126))
        try await wsTask.send(.string(text))
        #expect(try await wsTask.receive() == .string(text))
    }
#endif

    @Test
    func server_ReturnsWebSocketFrames() async throws {
        let address = Socket.makeAddressUnix(path: "foxing")
        try? Socket.unlink(address)
        let server = HTTPServer.make(address: address)
        await server.appendRoute("GET /socket", to: .webSocket(EchoWSMessageHandler()))
        try await startServer(server)

        let socket = try await AsyncSocket.connected(to: address)

        var request = HTTPRequest.make(path: "/socket")
        request.headers[.host] = "localhost"
        request.headers[.upgrade] = "websocket"
        request.headers[.connection] = "Keep-Alive, Upgrade"
        request.headers[.webSocketVersion] = "13"
        request.headers[.webSocketKey] = "ABCDEFGHIJKLMNOP".data(using: .utf8)!.base64EncodedString()
        try await socket.writeRequest(request)

        let response = try await socket.readResponse()
        #expect(response.headers[.webSocketAccept] == "9twnCz4Oi2Q3EuDqLAETCuip07c=")
        #expect(response.headers[.connection] == "upgrade")
        #expect(response.headers[.upgrade] == "websocket")

        let frame = WSFrame.make(fin: true, opcode: .text, mask: .mock, payload: "FlyingFox".data(using: .utf8)!)
        try await socket.writeFrame(frame)

        #expect(
            try await socket.readFrame() == WSFrame(
                fin: true,
                opcode: .text,
                mask: nil,
                payload: "FlyingFox".data(using: .utf8)!
            )
        )
        try? await socket.close()
    }

    @Test
    func server_ClosesWebSocket_WhenFrameExceedsConfiguredMaxSize() async throws {
        let address = Socket.makeAddressUnix(path: "foxing-max-frame")
        try? Socket.unlink(address)
        let server = HTTPServer(
            config: .init(address: address, webSocketMaxFrameSize: 16, logger: .disabled)
        )
        await server.appendRoute("GET /socket", to: .webSocket(EchoWSMessageHandler()))
        try await startServer(server)

        let socket = try await AsyncSocket.connected(to: address)

        var request = HTTPRequest.make(path: "/socket")
        request.headers[.host] = "localhost"
        request.headers[.upgrade] = "websocket"
        request.headers[.connection] = "Keep-Alive, Upgrade"
        request.headers[.webSocketVersion] = "13"
        request.headers[.webSocketKey] = "ABCDEFGHIJKLMNOP".data(using: .utf8)!.base64EncodedString()
        try await socket.writeRequest(request)
        _ = try await socket.readResponse()

        try await socket.writeFrame(.make(opcode: .text, mask: .mock, payload: Data(repeating: .ascii("a"), count: 16)))
        #expect(
            try await socket.readFrame() == .make(opcode: .text, payload: Data(repeating: .ascii("a"), count: 16))
        )

        try await socket.writeFrame(.make(opcode: .text, mask: .mock, payload: Data(repeating: .ascii("a"), count: 17)))
        #expect(
            try await socket.readFrame() == .close(code: .messageTooBig)
        )
        try? await socket.close()
    }

#if canImport(Darwin)
    @Test
    func defaultLogger_IsOSLog() async throws {
        if #available(iOS 14.0, tvOS 14.0, *) {
            #expect(HTTPServer.defaultLogger() is OSLogHTTPLogging)
        }
    }
#endif

    @Test
    func server_StartsOnUnixSocket() async throws {
        let tempFile = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString.prefix(8)).sock")
        let address = sockaddr_un.unix(path: tempFile.path)
        try? Socket.unlink(address)
        defer { try? Socket.unlink(address) }
        let server = HTTPServer.make(address: address)
        await server.appendRoute("*") { _ in
            return HTTPResponse.make(statusCode: .accepted)
        }
        try await startServer(server)

        let socket = try await AsyncSocket.connected(to: address)
        try await socket.writeRequest(.make())

        #expect(
            try await socket.readResponse().statusCode == .accepted
        )
        try? await socket.close()
    }

    @Test
    func server_StartsOnIP4Socket() async throws {
        let server = HTTPServer.make(address: .inet(port: 0))
        await server.appendRoute("*") { _ in
            return HTTPResponse.make(statusCode: .accepted)
        }
        let port = try await startServerWithPort(server)

        let socket = try await AsyncSocket.connected(to: .inet(ip4: "127.0.0.1", port: port))

        try await socket.writeRequest(.make())

        #expect(
            try await socket.readResponse().statusCode == .accepted
        )
        try? await socket.close()
    }

    @Test
    func server_SetsTCPNoDelay_OnAcceptedConnections() async throws {
        let server = HTTPServer.make(address: .inet(port: 0))
        await server.appendRoute("*") { _ in
            return HTTPResponse.make(statusCode: .accepted)
        }
        let port = try await startServerWithPort(server)

        let socket = try await AsyncSocket.connected(to: .inet(ip4: "127.0.0.1", port: port))
        try await socket.writeRequest(.make())
        #expect(
            try await socket.readResponse().statusCode == .accepted
        )

        let connection = try #require(await server.connections.first)
        #expect(try connection.socket.socket.getValue(for: .tcpNoDelay))
        try? await socket.close()
    }

    @Test
    func server_ConfiguresListeningSocket() async throws {
        let calls = Mutex(0)
        var config = HTTPServer.Configuration(address: .inet(port: 0), logger: .disabled)
        config.configureListeningSocket = { socket in
            try socket.setValue(true, for: BoolSocketOption(name: SO_KEEPALIVE))
            calls.withLock { $0 += 1 }
        }
        let server = HTTPServer(config: config)
        _ = try await startServerWithPort(server)

        #expect(calls.copy() == 1)
        let listening = try #require(await server.state?.socket)
        #expect(try listening.socket.getValue(for: BoolSocketOption(name: SO_KEEPALIVE)))
    }

    @Test
    func run_Throws_WhenConfigureListeningSocketThrows() async throws {
        var config = HTTPServer.Configuration(address: .inet(port: 0), logger: .disabled)
        config.configureListeningSocket = { _ in
            throw SocketError.unsupportedAddress
        }
        let server = HTTPServer(config: config)

        await #expect(throws: SocketError.unsupportedAddress) {
            try await server.run()
        }
        await #expect(throws: SocketError.unsupportedAddress) {
            try await server.waitUntilListening(timeout: 1)
        }
        #expect(await server.state == nil)
    }

    #if !canImport(WinSDK)
    // FIXME: This test fails non-deterministically on Windows
    @Test
    func server_AllowsExistingConnectionsToDisconnect_WhenStopped() async throws {
        let server = HTTPServer.make()
        let (handlerStarted, started) = AsyncStream<Void>.makeStream()
        let (handlerReleased, release) = AsyncStream<Void>.makeStream()
        await server.appendRoute("*") { _ in
            started.yield()
            for await _ in handlerReleased { break }
            return .make(statusCode: .ok)
        }
        let port = try await startServerWithPort(server)
        let socket = try await AsyncSocket.connected(to: .inet(ip4: "127.0.0.1", port: port))

        try await socket.writeRequest(.make())
        // the request is being handled before the server stops
        for await _ in handlerStarted { break }
        let taskStop = Task { await server.stop(timeout: 60) }
        // and finishes only once the server has stopped listening
        try await waitUntil { await !server.isListening }
        release.yield()

        try await #expect(
            socket.readResponse().statusCode == .ok
        )
        await taskStop.value
        try? await socket.close()
    }
    #endif

    @Test
    func server_DisconnectsWaitingRequests_WhenStopped() async throws {
        let server = HTTPServer.make()

        let port = try await startServerWithPort(server)
        let socket = try await AsyncSocket.connected(to: .inet(ip4: "127.0.0.1", port: port))

        try await waitUntil { await server.connections.count == 1 }

        // stop ends the idle connection itself, long before its timeout
        await server.stop(timeout: 60)

        #expect(await server.connections.count == 0)
        try? await socket.close()
    }

    @Test
    func server_Returns500_WhenHandlerTimesout() async throws {
        let server = HTTPServer.make(timeout: 0.5)
        await server.appendRoute("*") { _ in
            try await Task.sleep(seconds: 5)
            return .make(statusCode: .ok)
        }
        let port = try await startServerWithPort(server)

        let request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)")!)
        let (_, response) = try await URLSession.shared.data(for: request)

        #expect(
            (response as? HTTPURLResponse)?.statusCode == 500
        )
    }

    @Test
    func server_ListeningAddress_IP6() async throws {
        let server = HTTPServer.make(address: .inet6(port: 0))
        let port = try await startServerWithPort(server)
        #expect(
            await server.listeningAddress == .ip6("::", port: port)
        )
    }

#if canImport(Darwin)
    // docker containers don't like loopback
    @Test
    func server_ListeningAddress_Loopback() async throws {
        let server = HTTPServer.make(address: .loopback(port: 0))
        try await startServer(server)
        #expect(
            await server.listeningAddress != nil
        )
    }
#endif

    @Test
    func defaultLoggerFallback_IsPrintLogger() async throws {
        #expect(HTTPServer.defaultLogger(forceFallback: true) is PrintLogger)
    }

    @Test
    func waitUntilListing_WaitsUntil_SocketIsListening() async throws {
        let server = HTTPServer.make()

        let waiting = Task<Bool, any Error> {
            try await server.waitUntilListening()
            return true
        }

        _ = Task { try await server.run() }
        self.stopServer = server

        #expect(try await waiting.value == true)
    }

    @Test
    func waitUntilListing_ThrowsWhen_TaskIsCancelled() async {
        let server = HTTPServer.make()

        let waiting = Task<Bool, any Error> {
            try await server.waitUntilListening()
            return true
        }

        waiting.cancel()
        await #expect(throws: CancellationError.self) {
            try await waiting.value
        }
    }

    @Test
    func waitUntilListing_ThrowsWhen_TimeoutExpires() async throws {
        let server = HTTPServer.make()

        let waiting = Task<Bool, any Error> {
            try await server.waitUntilListening(timeout: 0.1)
            return true
        }

        await #expect {
            try await waiting.value
        } throws: { error in
            guard case .timeout = error as? SocketError else { return false }
            return true
        }
    }

    @Test
    func waitUntilListing_ThrowsBindError_WhenPortIsInUse() async throws {
        let server = HTTPServer.make()
        let port = try await startServerWithPort(server)

        let other = HTTPServer.make(port: port)
        let waiting = Task<Bool, any Error> {
            try await other.waitUntilListening(timeout: 5)
            return true
        }
        let running = Task { try await other.run() }

        await #expect {
            try await waiting.value
        } throws: { error in
            guard case .failed(type: "Bind", _, _) = error as? SocketError else { return false }
            return true
        }
        await #expect(throws: SocketError.self) {
            try await running.value
        }
    }

    @Test
    func run_DoesNotPreparePool_WhenPortIsInUse() async throws {
        let server = HTTPServer.make()
        let port = try await startServerWithPort(server)

        let pool = PrepareCountingPool()
        var config = HTTPServer.Configuration(port: port)
        config.pool = pool
        let other = HTTPServer(config: config)
        await #expect(throws: SocketError.self) {
            try await other.run()
        }

        #expect(pool.prepareCount == 0)
    }

    @Test
    func waitUntilListing_ThrowsBindError_WhenRunHasAlreadyFailed() async throws {
        let server = HTTPServer.make()
        let port = try await startServerWithPort(server)

        let other = HTTPServer.make(port: port)
        await #expect(throws: SocketError.self) {
            try await other.run()
        }

        await #expect {
            try await other.waitUntilListening(timeout: 5)
        } throws: { error in
            guard case .failed(type: "Bind", _, _) = error as? SocketError else { return false }
            return true
        }
    }

    @Test
    func routes_To_ParamaterPackWithRequest() async throws {
        let server = HTTPServer.make()
        await server.appendRoute("/fish/:id") { (request: HTTPRequest, id: String) in
            HTTPResponse.make(statusCode: .ok, body: "Hello \(id)".data(using: .utf8)!)
        }
        await server.appendRoute("/chips/:id") { (id: String) in
            HTTPResponse.make(statusCode: .ok, body: "Hello \(id)".data(using: .utf8)!)
        }
        let port = try await startServerWithPort(server)

        let socket = try await AsyncSocket.connected(to: .inet(ip4: "127.0.0.1", port: port))

        try await socket.writeRequest(.make("/fish/🐟", headers: [.connection: "keep-alive"]))

        #expect(
            try await socket.readResponse().bodyString == "Hello 🐟"
        )

        try await socket.writeRequest(.make("/chips/🍟"))

        #expect(
            try await socket.readResponse().bodyString == "Hello 🍟"
        )
        try? await socket.close()
    }

    @Test
    func requests_IncludeRemoteAddress() async throws {
        let server = HTTPServer.make()

        await server.appendRoute("/echo") { req in
            HTTPResponse.make(statusCode: .ok, body: (req.remoteIPAddress ?? "nil").data(using: .utf8)!)
        }

        let port = try await startServerWithPort(server)

        let socket = try await AsyncSocket.connected(to: .inet(ip4: "127.0.0.1", port: port))

        try await socket.writeRequest(.make("/echo"))
        #expect(
            try await socket.readResponse().bodyString != "nil"
        )
        try? await socket.close()
    }

    @Test
    func requests_IncludeLocalAddress() async throws {
        let server = HTTPServer.make(address: .inet(port: 0))
        let localAddress = Mutex<HTTPRequest.Address?>(nil)
        await server.appendRoute("*") { req in
            localAddress.withLock { $0 = req.localAddress }
            return HTTPResponse.make(statusCode: .accepted)
        }
        let port = try await startServerWithPort(server)

        // the server listens on the wildcard address; the request reports the one the client used
        let socket = try await AsyncSocket.connected(to: .inet(ip4: "127.0.0.1", port: port))
        try await socket.writeRequest(.make())
        #expect(
            try await socket.readResponse().statusCode == .accepted
        )

        #expect(localAddress.copy() == .ip4("127.0.0.1", port: port))
        try? await socket.close()
    }

    @Test
    func requests_IncludeLocalAddress_UnixSocket() async throws {
        let tempFile = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString.prefix(8)).sock")
        let address = sockaddr_un.unix(path: tempFile.path)
        try? Socket.unlink(address)
        defer { try? Socket.unlink(address) }
        let server = HTTPServer.make(address: address)
        let localAddress = Mutex<HTTPRequest.Address?>(nil)
        await server.appendRoute("*") { req in
            localAddress.withLock { $0 = req.localAddress }
            return HTTPResponse.make(statusCode: .accepted)
        }
        try await startServer(server)

        let socket = try await AsyncSocket.connected(to: address)
        try await socket.writeRequest(.make())
        #expect(
            try await socket.readResponse().statusCode == .accepted
        )

        #expect(localAddress.copy() == .unix(tempFile.path))
        try? await socket.close()
    }
}

extension HTTPServer {

    static func make(address: some SocketAddress,
                     timeout: TimeInterval = 15,
                     logger: any Logging = .disabled,
                     handler: (any HTTPHandler)? = nil) -> HTTPServer {
        HTTPServer(address: address,
                   timeout: timeout,
                   logger: logger,
                   handler: handler)
    }

    static func make(port: UInt16 = 0,
                     timeout: TimeInterval = 15,
                     sharedRequestReplaySize: Int? = nil,
                     logger: some Logging = .disabled,
                     handler: (any HTTPHandler)? = nil) -> HTTPServer {
        var config = Configuration(
            port: port,
            timeout: timeout,
            logger: logger
        )
        if let sharedRequestReplaySize {
            config.sharedRequestReplaySize = sharedRequestReplaySize
        }
        return HTTPServer(config: config, handler: handler)
    }

    static func make(port: UInt16 = 0,
                     timeout: TimeInterval = 15,
                     logger: some Logging = .disabled,
                     handler: @Sendable @escaping (HTTPRequest) async throws -> HTTPResponse) -> HTTPServer {
        HTTPServer(port: port,
                   timeout: timeout,
                   logger: logger,
                   handler: handler)
    }

    func waitForListeningPort(timeout: TimeInterval = 3) async throws -> UInt16 {
        try await waitUntilListening(timeout: timeout)
        switch listeningAddress {
        case let .ip4(_, port: port),
             let .ip6(_, port: port):
            return port
        default:
            throw Error.noPort
        }
    }

    private enum Error: Swift.Error {
        case noPort
    }
}



#if canImport(Darwin)
extension URLSessionWebSocketTask.Message {
    public static func == (lhs: URLSessionWebSocketTask.Message, rhs: URLSessionWebSocketTask.Message) -> Bool {
        switch (lhs, rhs) {
        case (.string(let lval), .string(let rval)):
            return lval == rval
        case (.data(let lval), .data(let rval)):
            return lval == rval
        default:
            return false
        }
    }
}

extension URLSessionWebSocketTask.Message: @retroactive Equatable { }
#endif

extension Task where Success == Never, Failure == Never {
    static func sleep(seconds: TimeInterval) async throws {
        try await sleep(nanoseconds: UInt64(1_000_000_000 * seconds))
    }

    /// Suspends until the current task is cancelled, then throws `CancellationError`.
    static func sleepUntilCancelled() async throws {
        let continuation = Mutex<IdentifiableContinuation<Void, Never>?>(nil)
        await withIdentifiableContinuation { c in
            continuation.withLock { $0 = c }
        } onCancel: { _ in
            // always called after the body, so the continuation is stored
            continuation.withLock { $0 }?.resume()
        }
        // A bare CancellationError() here means the deprecated Task.CancellationError,
        // and Swift.CancellationError doesn't exist before Swift 6.3.
        throw _Concurrency.CancellationError()
    }
}

private final class ErrorRecordingLogger: Logging {
    private let recorded = Mutex<[String]>([])

    var errors: [String] { recorded.copy() }

    func logDebug(_ debug: @autoclosure () -> String) { }
    func logInfo(_ info: @autoclosure () -> String) { }
    func logWarning(_ warning: @autoclosure () -> String) { }

    func logError(_ error: @autoclosure () -> String) {
        let message = error()
        recorded.withLock { $0.append("error: \(message)") }
    }

    func logCritical(_ critical: @autoclosure () -> String) {
        let message = critical()
        recorded.withLock { $0.append("critical: \(message)") }
    }
}

private final class PrepareCountingPool: AsyncSocketPool {
    private let count = Mutex(0)

    var prepareCount: Int { count.copy() }

    func prepare() async throws {
        count.withLock { $0 += 1 }
    }

    func run() async throws { }

    func suspendSocket(_ socket: Socket, untilReadyFor events: Socket.Events) async throws {
        throw SocketError.disconnected
    }
}

/// Holds the first suspension, which is the listener waiting to accept, until the socket is
/// removed from the pool or the listener's task is cancelled. Then it records the address of
/// the socket, or `nil` once the socket is closed, and returns as if a connection was ready.
private final class ListenerHoldingPool: AsyncSocketPool {
    private let pool: any AsyncSocketPool = HTTPServer.defaultPool()
    private let state = Mutex(State())
    private let held: AsyncStream<Void>.Continuation
    private let released: AsyncStream<Void>
    private let release: AsyncStream<Void>.Continuation

    /// Yields once the listener is held.
    let listenerHeld: AsyncStream<Void>

    private struct State {
        var isListenerHeld = false
        var address: Socket.Address?
    }

    init() {
        (listenerHeld, held) = AsyncStream.makeStream()
        (released, release) = AsyncStream.makeStream()
    }

    var listenerAddressWhenReleased: Socket.Address? {
        state.withLock { $0.address }
    }

    func prepare() async throws {
        try await pool.prepare()
    }

    func run() async throws {
        try await pool.run()
    }

    func suspendSocket(_ socket: Socket, untilReadyFor events: Socket.Events) async throws {
        let isListener = state.withLock {
            let isFirst = !$0.isListenerHeld
            $0.isListenerHeld = true
            return isFirst
        }
        if isListener {
            held.yield()
            // ends when the socket is removed, or the task is cancelled
            for await _ in released { break }
            let address = try? socket.sockname()
            state.withLock { $0.address = address }
            return
        }
        try await pool.suspendSocket(socket, untilReadyFor: events)
    }

    func removeSocket(_ socket: Socket) async {
        await pool.removeSocket(socket)
        release.yield()
    }

    func closeSocket(_ socket: Socket) async throws {
        try await pool.closeSocket(socket)
    }
}

/// Writes "bye" and returns, leaving the server to close the connection.
private struct ByeTunnelHandler: HTTPTunnelHandler {
    func handleTunnel(_ tunnel: HTTPTunnel) async throws {
        try await tunnel.write(Data("bye".utf8))
    }
}
