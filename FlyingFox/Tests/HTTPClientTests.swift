//
//  HTTPClientTests.swift
//  FlyingFox
//
//  Created by Simon Whitty on 8/06/2024.
//  Copyright © 2024 Simon Whitty. All rights reserved.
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
import Testing
#if !canImport(Darwin)
import Synchronization
#endif

struct HTTPClientTests {

    @Test
    func client_makes_request_with_local_address_IP4() async throws {
        // given
        let server = HTTPServer(address: .inet(port: 0))
        let addresses = Mutex<(remote: HTTPRequest.Address?, local: HTTPRequest.Address?)>((nil, nil))
        await server.appendRoute("POST /register") { req in
            addresses.withLock { $0 = (req.remoteAddress, req.localAddress) }
            return try await HTTPResponse(statusCode: .ok, body: req.bodyData)
        }
        let task = Task { try await server.run() }
        defer { task.cancel() }
        var client = HTTPClient()

        // when
        let port = try await server.waitForListeningPort()
        var localAddress: HTTPRequest.Address?
        let response = try await client.sendHTTPRequest(to: .inet(ip4: "127.0.0.1", port: port)) { address in
            localAddress = address
            return .make(method: .POST, path: "/register", body: Data("\(address)".utf8))
        }

        // then
        let address = try #require(localAddress)
        guard case let .ip4(ip, port: localPort) = address else {
            Issue.record("expected an IPv4 address, got \(address)")
            return
        }
        #expect(ip == "127.0.0.1")
        #expect(localPort != 0)
        #expect(response.statusCode == .ok)
        #expect(try await response.bodyData == Data("\(address)".utf8))
        #expect(addresses.copy().remote == address)
        #expect(addresses.copy().local == .ip4("127.0.0.1", port: port))
    }

    @Test(arguments: ["/small", "/chunked"])
    func client_receives_headResponse_withoutBody(path: String) async throws {
        // given
        let server = HTTPServer(address: .inet(port: 0))
        await server.appendRoute("/small") { _ in .make(body: Data("Hello".utf8)) }
        await server.appendRoute("/chunked") { _ in .makeChunked(body: Data("Hello".utf8)) }
        let task = Task { try await server.run() }
        defer { task.cancel() }
        var client = HTTPClient()

        // when
        let port = try await server.waitForListeningPort()
        let response = try await client.sendHTTPRequest(.make(method: .HEAD, path: path), to: .inet(ip4: "127.0.0.1", port: port))

        // then
        #expect(response.statusCode == .ok)
        #expect(response.headers[path == "/small" ? .contentLength : .transferEncoding] == (path == "/small" ? "5" : "chunked"))
        #expect(try await response.bodyData.isEmpty)
    }

    #if !canImport(WinSDK)
    // An unbound Unix domain socket has an unnamed local address on Darwin and Linux;
    // Winsock isn't known to report one.
    @Test
    func client_makes_request_with_local_address_UnixSocket() async throws {
        // given
        let tempFile = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString.prefix(8)).sock")
        let socketAddress = sockaddr_un.unix(path: tempFile.path)
        try? Socket.unlink(socketAddress)
        defer { try? Socket.unlink(socketAddress) }
        let server = HTTPServer(address: socketAddress)
        let localAddress = Mutex<HTTPRequest.Address?>(nil)
        await server.appendRoute("*") { req in
            localAddress.withLock { $0 = req.localAddress }
            return HTTPResponse(statusCode: .accepted)
        }
        let task = Task { try await server.run() }
        defer { task.cancel() }
        var client = HTTPClient()

        // when
        try await server.waitUntilListening()
        var clientAddress: HTTPRequest.Address?
        let response = try await client.sendHTTPRequest(to: socketAddress) { address in
            clientAddress = address
            return .make()
        }

        // then
        #expect(response.statusCode == .accepted)
        #expect(clientAddress == .unix(""))
        #expect(localAddress.copy() == .unix(tempFile.path))
    }
    #endif

    @Test
    func client_makes_request_on_callers_actor() async throws {
        // given
        let server = HTTPServer(address: .inet(port: 0))
        await server.appendRoute("POST /register") { req in
            try await HTTPResponse(statusCode: .ok, body: req.bodyData)
        }
        let task = Task { try await server.run() }
        defer { task.cancel() }
        let registrar = Registrar()

        // when
        let port = try await server.waitForListeningPort()
        let response = try await registrar.register(to: port)

        // then
        let address = try #require(await registrar.localAddress)
        #expect(response.statusCode == .ok)
        #expect(try await response.bodyData == Data("\(address)".utf8))
    }

    @Test
    func client_throws_error_from_makeRequest() async throws {
        // given
        let server = HTTPServer(address: .inet(port: 0))
        let task = Task { try await server.run() }
        defer { task.cancel() }
        var client = HTTPClient()

        // when
        let port = try await server.waitForListeningPort()

        // then
        await #expect(throws: SocketError.disconnected) {
            try await client.sendHTTPRequest(to: .inet(ip4: "127.0.0.1", port: port)) { _ in
                throw SocketError.disconnected
            }
        }
    }

#if canImport(Darwin)
    @Test
    func client_sends_request() async throws {
        // given
        let server = HTTPServer(address: .loopback(port: 0))
        let task = Task { try await server.run() }
        defer { task.cancel() }
        var client = HTTPClient()

        // when
        let port = try await server.waitForListeningPort()
        let response = try await client.sendHTTPRequest(HTTPRequest.make(), to: .loopback(port: port))

        // then
        #expect(response.statusCode == .notFound)
    }

    @Test
    func client_receives_headers_and_body_larger_than_read_buffer() async throws {
        // given
        let body = Data((0..<20_000).map { UInt8(truncatingIfNeeded: $0) })
        let server = HTTPServer(address: .loopback(port: 0))
        await server.appendRoute("GET /large") { _ in
            HTTPResponse(statusCode: .ok, headers: [HTTPHeader("X-Marker"): "fish"], body: body)
        }
        let task = Task { try await server.run() }
        defer { task.cancel() }
        var client = HTTPClient()

        // when
        let port = try await server.waitForListeningPort()
        let response = try await client.sendHTTPRequest(.make(path: "/large"), to: .loopback(port: port))

        // then
        #expect(response.statusCode == .ok)
        #expect(response.headers[HTTPHeader("X-Marker")] == "fish")
        #expect(try await response.bodyData == body)
    }

    @Test
    func client_makes_request_with_local_address_IP6() async throws {
        // given
        let server = HTTPServer(address: .loopback(port: 0))
        let remoteAddress = Mutex<HTTPRequest.Address?>(nil)
        await server.appendRoute("*") { req in
            remoteAddress.withLock { $0 = req.remoteAddress }
            return HTTPResponse(statusCode: .accepted)
        }
        let task = Task { try await server.run() }
        defer { task.cancel() }
        var client = HTTPClient()

        // when
        let port = try await server.waitForListeningPort()
        var localAddress: HTTPRequest.Address?
        let response = try await client.sendHTTPRequest(to: .loopback(port: port)) { address in
            localAddress = address
            return .make()
        }

        // then
        let address = try #require(localAddress)
        guard case let .ip6(ip, port: localPort) = address else {
            Issue.record("expected an IPv6 address, got \(address)")
            return
        }
        #expect(ip == "::1")
        #expect(localPort != 0)
        #expect(response.statusCode == .accepted)
        #expect(remoteAddress.copy() == address)
    }
#endif
}

private actor Registrar {
    var localAddress: HTTPRequest.Address?

    func register(to port: UInt16) async throws -> HTTPResponse {
        var client = HTTPClient()
        // the closure reads and writes the actor's state, so it must run on the actor
        return try await client.sendHTTPRequest(to: .inet(ip4: "127.0.0.1", port: port)) { address in
            localAddress = address
            return .make(method: .POST, path: "/register", body: Data("\(address)".utf8))
        }
    }
}
