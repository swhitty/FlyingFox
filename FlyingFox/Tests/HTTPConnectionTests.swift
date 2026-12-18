//
//  HTTPConnectionTests.swift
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
import FlyingSocks
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing

struct HTTPConnectionTests {

    @Test
    func connection_ReceivesRequest() async throws {
        let (s1, s2) = try await AsyncSocket.makePair()

        let connection = HTTPConnection(socket: s1)
        try await s2.writeString(
            """
            GET /hello/world HTTP/1.1\r
            Content-Length: 5
            \r
            Hello

            """
        )

        let request = try await connection.requests.first()
        #expect(
            await request == .make(
                method: .GET,
                version: .http11,
                path: "/hello/world",
                headers: [.contentLength: "5"],
                body: "Hello".data(using: .utf8)!
            )
        )

        try await s1.close()
        try await s2.close()
    }

    @Test
    func connectionRequestsAreReceived_WhileConnectionIsKeptAlive() async throws {
        let (s1, s2) = try await AsyncSocket.makePair()

        let connection = HTTPConnection(socket: s1)
        try await s2.writeString(
            """
            GET /hello HTTP/1.1\r
            Connection: Keep-Alive\r
            \r
            GET /hello HTTP/1.1\r
            Connection: Keep-Alive\r
            \r
            GET /hello HTTP/1.1\r
            Connection: close\r
            \r

            """
        )

        let count = try await connection.requests.reduce(0, { count, _ in count + 1 })
        #expect(count == 3)

        try await s1.close()
        try await s2.close()
    }

    @Test
    func complete_EndsRequests_WhileWaitingForARequest() async throws {
        let (s1, s2) = try await AsyncSocket.makePair()
        let connection = HTTPConnection(socket: s1)

        let task = Task {
            let requests = connection.requests.makeAsyncIterator()
            return try await requests.next()
        }
        try await Task.sleep(for: .milliseconds(50))
        connection.complete()

        #expect(try await task.value == nil)

        try await s1.close()
        try await s2.close()
    }

    @Test
    func complete_LetsTheCurrentRequestFinish() async throws {
        let (s1, s2) = try await AsyncSocket.makePair()
        let connection = HTTPConnection(socket: s1)
        try await s2.writeString("GET /hello HTTP/1.1\r\nConnection: keep-alive\r\n\r\n")

        let requests = connection.requests.makeAsyncIterator()
        #expect(try await requests.next()?.path == "/hello")

        connection.complete()

        #expect(!Task.isCancelled)
        try await connection.sendResponse(.make(statusCode: .ok, headers: [.date: "Sun, 06 Nov 1994 08:49:37 GMT"]))
        #expect(try await s2.readString(length: 17) == "HTTP/1.1 200 OK\r\n")
        #expect(try await requests.next() == nil)

        try await s1.close()
        try await s2.close()
    }

    @Test
    func connectionResponse_IsSent() async throws {
        let (s1, s2) = try await AsyncSocket.makePair()

        let connection = HTTPConnection(socket: s1)

        try await connection.sendResponse(
            .make(version: .http11,
                  statusCode: .gone,
                  headers: [.date: "Sun, 06 Nov 1994 08:49:37 GMT"],
                  body: "Hello World!".data(using: .utf8)!)
        )

        let response = try await s2.readString(length: 90)
        #expect(
            response == """
            HTTP/1.1 410 Gone\r
            Content-Length: 12\r
            Date: Sun, 06 Nov 1994 08:49:37 GMT\r
            \r
            Hello World!
            """
        )
    }

    #if !canImport(WinSDK)
    @Test
    func connectionResponse_SendsSmallBodyWithHead_InOneWrite() async throws {
        // each write to a datagram socket is read whole, and on its own
        let (s1, s2) = try await AsyncSocket.makePair(pool: .client, type: .datagram)
        let connection = HTTPConnection(socket: s1)

        try await connection.sendResponse(
            .make(headers: [.date: "Sun, 06 Nov 1994 08:49:37 GMT"],
                  body: "Hello World!".data(using: .utf8)!)
        )

        #expect(
            try await String(decoding: s2.read(atMost: 4096), as: UTF8.self) == """
            HTTP/1.1 200 OK\r
            Content-Length: 12\r
            Date: Sun, 06 Nov 1994 08:49:37 GMT\r
            \r
            Hello World!
            """
        )
        try await s1.close()
        try await s2.close()
    }

    @Test
    func connectionResponse_SendsStreamedBodyAfterHead() async throws {
        let (s1, s2) = try await AsyncSocket.makePair(pool: .client, type: .datagram)
        let connection = HTTPConnection(socket: s1)

        try await connection.sendResponse(
            .makeChunked(headers: [.date: "Sun, 06 Nov 1994 08:49:37 GMT"],
                         body: "Hello".data(using: .utf8)!)
        )

        #expect(
            try await String(decoding: s2.read(atMost: 4096), as: UTF8.self) == """
            HTTP/1.1 200 OK\r
            Date: Sun, 06 Nov 1994 08:49:37 GMT\r
            Transfer-Encoding: chunked\r
            \r

            """
        )
        try await s1.close()
        try await s2.close()
    }
    #endif

    // a body is sent along with the head when it is small, and after it when it is large
    @Test(arguments: [0, 1, 4096, 4097, 1_000_000])
    func connectionResponse_SendsWholeBody(count: Int) async throws {
        let (s1, s2) = try await AsyncSocket.makePair()
        let connection = HTTPConnection(socket: s1)
        let body = Data((0..<count).map { UInt8(truncatingIfNeeded: $0) })

        async let sent: Void = connection.sendResponse(
            .make(headers: [.date: "Sun, 06 Nov 1994 08:49:37 GMT"], body: body)
        )
        let head = """
        HTTP/1.1 200 OK\r
        Content-Length: \(count)\r
        Date: Sun, 06 Nov 1994 08:49:37 GMT\r
        \r

        """
        #expect(try await s2.readString(length: head.utf8.count) == head)
        #expect(try await Data(s2.read(bytes: count)) == body)
        try await sent
        try await s1.close()
        try await s2.close()
    }

    @Test
    func connectionResponses_DoNotIncludeBytesOfEarlierResponses() async throws {
        let (s1, s2) = try await AsyncSocket.makePair()
        let connection = HTTPConnection(socket: s1)

        // every response is encoded into the same buffer
        for body in ["A much longer body than those that follow it", "", "Fish", "Chips"] {
            try await connection.sendResponse(
                .make(headers: [.date: "Sun, 06 Nov 1994 08:49:37 GMT"], body: body.data(using: .utf8)!)
            )
            let response = """
            HTTP/1.1 200 OK\r
            Content-Length: \(body.utf8.count)\r
            Date: Sun, 06 Nov 1994 08:49:37 GMT\r
            \r
            \(body)
            """
            #expect(try await s2.readString(length: response.utf8.count) == response)
        }

        // nothing was sent after the last response
        try await s1.close()
        await #expect(throws: SocketError.disconnected) {
            try await s2.read()
        }
        try await s2.close()
    }

    @Test
    func connectionResponse_IncludesGeneratedDateHeader() async throws {
        let (s1, s2) = try await AsyncSocket.makePair()

        let connection = HTTPConnection(socket: s1)

        try await connection.sendResponse(
            .make(version: .http11,
                  statusCode: .ok,
                  body: "Hello World!".data(using: .utf8)!)
        )

        // IMF-fixdate is fixed width so the response length is deterministic.
        let response = try await s2.readString(length: 88)
        let expected = #"""
        ^HTTP/1\.1 200 OK\r\nContent-Length: 12\r\nDate: (Mon|Tue|Wed|Thu|Fri|Sat|Sun), \d{2} (Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) \d{4} \d{2}:\d{2}:\d{2} GMT\r\n\r\nHello World!$
        """#
        #expect(
            response.range(of: expected, options: .regularExpression) != nil
        )

        try await s1.close()
        try await s2.close()
    }

    @Test
    func connectionTunnel_ReceivesBytesSentWithTheRequest() async throws {
        let (s1, s2) = try await AsyncSocket.makePair()

        let connection = HTTPConnection(socket: s1)
        // the client sends its first bytes before the response, as an APC may
        try await s2.writeString("CONNECT / HTTP/1.1\r\nHost: example:17221\r\n\r\nping")
        let request = try await connection.requests.first()
        #expect(request.method == .CONNECT)

        let task = Task {
            try await connection.sendResponse(HTTPResponse(tunnel: EchoTunnelHandler()))
        }
        // the head has a Date but no Content-Length or Transfer-Encoding (RFC 9110 Section 9.3.6)
        let response = try await s2.readString(length: 56)
        let expected = #"""
        ^HTTP/1\.1 200 OK\r\nDate: [A-Za-z]{3}, \d{2} [A-Za-z]{3} \d{4} \d{2}:\d{2}:\d{2} GMT\r\n\r\n$
        """#
        #expect(response.range(of: expected, options: .regularExpression) != nil)
        #expect(try await s2.readString(length: 4) == "ping")
        try await s2.writeString("pong")
        #expect(try await s2.readString(length: 4) == "pong")

        // the client closing ends the tunnel's bytes rather than throwing into the handler
        try await s2.close()
        try await task.value
        try await s1.close()
    }

    @Test
    func connectionTunnel_SetsSocketOptions() async throws {
        let (s1, s2) = try await AsyncSocket.makePair()

        let connection = HTTPConnection(socket: s1)
        try await s2.writeString("CONNECT / HTTP/1.1\r\nHost: example:17221\r\n\r\n")
        _ = try await connection.requests.first()

        try await connection.sendResponse(HTTPResponse(tunnel: SendBufferTunnelHandler(size: 65536)))
        #expect(try s1.socket.getValue(for: .sendBufferSize) >= 65536)

        try await s1.close()
        try await s2.close()
    }

    @Test
    func connectionDisconnects_WhenErrorIsReceived() async throws {
        let (s1, s2) = try await AsyncSocket.makePair()

        try await s2.close()
        let connection = HTTPConnection(socket: s1)

        let count = try await connection.requests.reduce(0, { count, _ in count + 1 })
        #expect(count == 0)

        try await connection.close()
    }

    @Test
    func connectionHostName() {
        #expect(
            HTTPConnection.makeIdentifier(from: .ip4("8.8.8.8", port: 8080)) == "8.8.8.8"
        )
        #expect(
            HTTPConnection.makeIdentifier(from: .ip6("::1", port: 8080)) == "::1"
        )
        #expect(
            HTTPConnection.makeIdentifier(from: .unix("/var/sock/fox")) == "/var/sock/fox"
        )
    }

    @Test
    func webSocket_UnmaskedClientFrame_ClosesWithProtocolError() async throws {
        // RFC 6455 §5.1: "The server MUST close the connection upon receiving
        // a frame that is not masked. In this case, a server MAY send a Close
        // frame with a status code of 1002 (protocol error)."
        // Frame equality also asserts the close frame leaves the wire
        // unmasked; `sendResponse` returning proves the response loop
        // terminates — the owning `HTTPServer` then closes the socket.
        let (s1, s2) = try await AsyncSocket.makePair()
        let connection = HTTPConnection(socket: s1)

        let response = Task {
            try await connection.sendResponse(HTTPResponse(webSocket: MessageFrameWSHandler.make()))
        }

        _ = try await s2.readResponse()
        try await s2.writeFrame(.fish)

        // .close(message:) carries WSCloseCode.protocolError (1002).
        #expect(
            try await s2.readFrame() == .close(message: "Protocol Error")
        )
        try await response.value

        try await s1.close()
        try await s2.close()
    }

    @Test
    func webSocket_OversizedClientFrame_ClosesWithMessageTooBig() async throws {
        // RFC 6455 §7.4.1: 1009 indicates a message too big to process. The
        // frame's declared length is checked before its payload is read.
        let (s1, s2) = try await AsyncSocket.makePair()
        let connection = HTTPConnection(socket: s1, webSocketMaxFrameSize: 1024)

        let response = Task {
            try await connection.sendResponse(HTTPResponse(webSocket: MessageFrameWSHandler.make()))
        }

        _ = try await s2.readResponse()
        try await s2.writeFrame(.make(opcode: .binary, mask: .mock, payload: Data(count: 1025)))

        #expect(
            try await s2.readFrame() == .close(code: .messageTooBig)
        )
        try await response.value

        try await s1.close()
        try await s2.close()
    }

    @Test
    func webSocket_MaskedClientFrames_AreDeliveredToHandlerUnmasked() async throws {
        // Wire masks are consumed by `decodeClientFrame`; handlers receive
        // frames with `mask == nil` and the payload already unmasked.
        let (s1, s2) = try await AsyncSocket.makePair()
        let connection = HTTPConnection(socket: s1)

        let response = Task {
            try await connection.sendResponse(HTTPResponse(webSocket: MaskReportingWSHandler()))
        }

        _ = try await s2.readResponse()
        try await s2.writeFrame(.fish.masked())

        #expect(
            try await s2.readFrame() == .make(
                opcode: .binary,
                payload: Data([1]) + "Fish".data(using: .utf8)!
            )
        )

        response.cancel()
        try await s1.close()
        try await s2.close()
    }

    @Test
    func webSocket_ClientDisconnect_EndsConnectionWithoutError() async throws {
        // A peer that closes TCP without sending a Close frame ends the client
        // stream (SocketError.disconnected → nil); the handler's output then
        // finishes and the response loop completes cleanly.
        let (s1, s2) = try await AsyncSocket.makePair()
        let connection = HTTPConnection(socket: s1)

        let response = Task {
            try await connection.sendResponse(HTTPResponse(webSocket: MessageFrameWSHandler.make()))
        }

        _ = try await s2.readResponse()
        try await s2.close()

        try await response.value

        try await s1.close()
    }
}

private struct MaskReportingWSHandler: WSHandler {
    // Echoes each frame as binary: first byte 1 when the received frame had
    // no mask, followed by the received payload.
    func makeFrames(for client: AsyncThrowingStream<WSFrame, any Error>) async throws -> AsyncStream<WSFrame> {
        AsyncStream { continuation in
            let task = Task {
                do {
                    for try await frame in client {
                        continuation.yield(
                            WSFrame(fin: true,
                                    opcode: .binary,
                                    mask: nil,
                                    payload: Data([frame.mask == nil ? 1 : 0]) + frame.payload)
                        )
                    }
                } catch { }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

private extension HTTPConnection {
    init(socket: AsyncSocket, webSocketMaxFrameSize: Int = 16_777_216) {
        self.init(
            socket: socket,
            decoder: HTTPDecoder.make(),
            logger: .disabled,
            webSocketMaxFrameSize: webSocketMaxFrameSize
        )
    }
}

extension AsyncSequence {
    @concurrent func first() async throws -> Element {
        guard let next = try await first(where: { _ in true }) else {
            throw AsyncSequenceError("Premature termination")
        }
        return next
    }
}

extension HTTPRequest {
    static func ==(lhs: HTTPRequest, rhs: HTTPRequest) async -> Bool {
        let lhsData = try? await lhs.bodyData
        let rhsData = try? await rhs.bodyData
        guard let lhsData, let rhsData else { return false }
        return lhs.method == rhs.method &&
               lhs.version == rhs.version &&
               lhs.path == rhs.path &&
               lhs.query == rhs.query &&
               lhs.headers == rhs.headers &&
               lhsData == rhsData
    }
}

/// Writes back what the client sends until it closes.
private struct EchoTunnelHandler: HTTPTunnelHandler {
    func handleTunnel(_ tunnel: HTTPTunnel) async throws {
        var iterator = tunnel.bytes.makeAsyncIterator()
        while let buffer = try await iterator.nextBuffer(suggested: 64) {
            try await tunnel.write(Data(buffer))
        }
    }
}

/// Sets the connection's send buffer size, then returns.
private struct SendBufferTunnelHandler: HTTPTunnelHandler {
    var size: Int32

    func handleTunnel(_ tunnel: HTTPTunnel) async throws {
        try tunnel.setValue(size, for: .sendBufferSize)
    }
}
