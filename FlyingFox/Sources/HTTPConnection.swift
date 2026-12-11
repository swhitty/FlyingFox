//
//  HTTPConnection.swift
//  FlyingFox
//
//  Created by Simon Whitty on 13/02/2022.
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

import FlyingSocks
import Foundation
#if !canImport(Darwin)
import Synchronization
#endif

struct HTTPConnection: Sendable {

    let hostname: String
    let socket: AsyncSocket
    private let bytes: AsyncBufferingSequence<AsyncSocketReadSequence>
    private let decoder: HTTPDecoder
    private let logger: any Logging
    private let webSocketMaxFrameSize: Int
    let requests: HTTPRequestSequence<AsyncSocketReadSequence>

    init(socket: AsyncSocket, decoder: HTTPDecoder, logger: some Logging, webSocketMaxFrameSize: Int) {
        self.socket = socket
        self.decoder = decoder
        self.logger = logger
        self.webSocketMaxFrameSize = webSocketMaxFrameSize

        // Wrap socket.bytes once per connection so header parsing, body
        // reading, and any subsequent protocol upgrade all share a single
        // 4 KB read buffer. Without this, the HTTP decoder pulls one byte
        // per syscall through `iterator.next()` while parsing the status
        // line and headers.
        let bytes = AsyncBufferingSequence(socket.bytes)
        let (peer, identifier) = HTTPConnection.makeIdentifier(from: socket.socket)
        self.hostname = identifier
        self.bytes = bytes
        self.requests = HTTPRequestSequence(
            bytes: bytes,
            decoder: decoder,
            remoteAddress: peer,
            localAddress: try? socket.socket.sockname()
        )
    }

    func complete() {
        requests.complete()
    }

    func sendResponse(_ response: HTTPResponse) async throws {
        var response = response
        // RFC 9110 §6.6.1: an origin server with a clock MUST send Date on
        // 2xx/3xx/4xx responses and MAY on 1xx/5xx; handler-supplied values win.
        if response.headers[.date] == nil {
            response.headers[.date] = HTTPDate.string(from: Date())
        }
        let header = HTTPEncoder.encodeResponseHeader(response)

        switch response.payload {
        case .httpBody(let sequence):
            try await socket.write(header)
            var sent = 0
            for try await chunk in sequence {
                do {
                    try await socket.write(chunk)
                    sent += chunk.count
                } catch {
                    let total = sequence.count.map(String.init) ?? "unknown"
                    throw Error("\(error.localizedDescription), sent: \(sent)/\(total).")
                }
            }
        case .webSocket(let handler):
            let tunnel = WSTunnelHandler(handler: handler, maxFrameSize: webSocketMaxFrameSize)
            try await switchToTunnel(with: tunnel, response: header, protocol: "websocket")
        case .tunnel(let handler):
            try await switchToTunnel(with: handler, response: header, protocol: "tunnel")
        }
    }

    func switchToTunnel(with handler: some HTTPTunnelHandler, response: Data, protocol name: String) async throws {
        try await socket.write(response)
        logger.logSwitchProtocol(self, to: name)
        requests.complete()
        // the connection-wide buffered stream, so bytes already read past the request reach
        // the handler first. The handler never sees the socket itself, so the connection
        // alone reads from and closes it.
        try await handler.handleTunnel(HTTPTunnel(socket: socket, bytes: bytes))
    }

    func close() async throws {
        try await socket.close()
    }

    struct Error: LocalizedError {
        var errorDescription: String?

        init(_ description: String) {
            self.errorDescription = description
        }
    }
}

extension HTTPConnection: Hashable {

    static func == (lhs: HTTPConnection, rhs: HTTPConnection) -> Bool {
        lhs.socket.socket.file == rhs.socket.socket.file
    }

    func hash(into hasher: inout Hasher) {
        socket.socket.file.hash(into: &hasher)
    }
}

/// Decodes requests from a connection inline in the task iterating it.
///
/// `complete()` ends the sequence, cancelling the task iterating it if that task is decoding a request.
final class HTTPRequestSequence<Base: AsyncBufferedSequence>: AsyncSequence, AsyncIteratorProtocol, Sendable where Base.Element == UInt8 {
    typealias Element = HTTPRequest
    private let bytes: AsyncBufferingSequence<Base>
    private let remoteAddress: HTTPRequest.Address?
    private let localAddress: HTTPRequest.Address?
    private let decoder: HTTPDecoder
    private let state = Mutex(State())

    private struct State {
        var isComplete = false
        var decoding: DecodingTask?
    }

    // The task inside `next()`, decoding a request. It is stored only while that task is
    // inside `next()`, so it is alive whenever `complete()` cancels it.
    private struct DecodingTask: @unchecked Sendable {
        let task: UnsafeCurrentTask
    }

    init(bytes: AsyncBufferingSequence<Base>, decoder: HTTPDecoder, remoteAddress: Socket.Address?, localAddress: Socket.Address?) {
        self.bytes = bytes
        self.decoder = decoder
        self.remoteAddress = remoteAddress.map(HTTPRequest.Address.make)
        self.localAddress = localAddress.map(HTTPRequest.Address.make)
    }

    fileprivate func complete() {
        state.withLock {
            $0.isComplete = true
            $0.decoding?.task.cancel()
        }
    }

    func makeAsyncIterator() -> HTTPRequestSequence { self }

    func next() async throws -> HTTPRequest? {
        let isStarted = withUnsafeCurrentTask { task in
            state.withLock {
                guard !$0.isComplete else { return false }
                $0.decoding = task.map(DecodingTask.init)
                return true
            }
        }
        guard isStarted else { return nil }

        do {
            var request = try await decoder.decodeRequest(from: bytes)
            let isComplete = state.withLock {
                $0.decoding = nil
                if !request.shouldKeepAlive {
                    $0.isComplete = true
                }
                return $0.isComplete
            }
            // complete() may have cancelled this task once the request was read:
            // stop rather than handle it in a cancelled task.
            if isComplete && Task.isCancelled {
                return nil
            }
            request.remoteAddress = remoteAddress
            request.localAddress = localAddress
            return request
        } catch SocketError.disconnected, is SequenceTerminationError {
            state.withLock { $0.decoding = nil }
            return nil
        } catch {
            let isComplete = state.withLock {
                $0.decoding = nil
                return $0.isComplete
            }
            // complete() cancelled the decode: the sequence ends rather than fails.
            if isComplete && error is CancellationError {
                return nil
            }
            throw error
        }
    }
}

extension HTTPConnection {

    static func makeIdentifier(from socket: Socket) -> (address: Socket.Address?, identifier: String) {
        guard let peer = try? socket.remotePeer() else {
            return (nil, "unknown")
        }

        if case .unix = peer, let unixAddress = try? socket.sockname() {
            return (peer, makeIdentifier(from: unixAddress))
        } else {
            return (peer, makeIdentifier(from: peer))
        }
    }

    static func makeIdentifier(from peer: Socket.Address) -> String {
        switch peer {
        case .ip4(let address, port: _):
            return address
        case .ip6(let address, port: _):
            return address
        case .unix(let path):
            return path
        }
    }
}
