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
    private let bytes: AsyncBufferingSequence
    private let output = OutputBuffer()
    private let decoder: HTTPDecoder
    private let logger: any Logging
    private let webSocketMaxFrameSize: Int
    let requests: HTTPRequestSequence

    init(socket: AsyncSocket, decoder: HTTPDecoder, logger: some Logging, webSocketMaxFrameSize: Int) {
        self.socket = socket
        self.decoder = decoder
        self.logger = logger
        self.webSocketMaxFrameSize = webSocketMaxFrameSize

        // Wrap the socket once per connection so header parsing, body
        // reading, and any subsequent protocol upgrade all share a single
        // 4 KB read buffer. Without this, the HTTP decoder pulls one byte
        // per syscall through `iterator.next()` while parsing the status
        // line and headers.
        let bytes = AsyncBufferingSequence(socket)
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

    func sendResponse(_ response: HTTPResponse, for method: HTTPMethod = .GET) async throws {
        var response = response
        // RFC 9110 §6.6.1: an origin server with a clock MUST send Date on
        // 2xx/3xx/4xx responses and MAY on 1xx/5xx; handler-supplied values win.
        if response.headers[.date] == nil {
            response.headers[.date] = HTTPDate.string(from: Date())
        }
        switch response.payload {
        case .httpBody(let sequence):
            if method == .HEAD {
                // RFC 9110 §9.3.2: the headers are those of the response to GET, but its body MUST NOT be sent
                return try await sendHead(of: response)
            }
            if let body = sequence.storage.data, body.count <= Self.maxBodySizeSentWithHead {
                // a small body shares the write, and so the packet, of its head
                return try await sendHead(of: response, followedBy: body)
            }
            try await sendHead(of: response)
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
            try await sendHead(of: response)
            let tunnel = WSTunnelHandler(handler: handler, maxFrameSize: webSocketMaxFrameSize)
            try await switchToTunnel(with: tunnel, protocol: "websocket")
        case .tunnel(let handler):
            try await sendHead(of: response)
            try await switchToTunnel(with: handler, protocol: "tunnel")
        }
    }

    static let maxBodySizeSentWithHead = 4096

    /// Encodes the head, and `body`, into the connection's buffer and sends them with one write.
    private func sendHead(of response: HTTPResponse, followedBy body: Data = Data()) async throws {
        var bytes = output.take()
        defer { output.put(bytes) }
        bytes.removeAll(keepingCapacity: true)
        HTTPEncoder.encodeResponseHead(response, followedBy: body, into: &bytes)
        let slice = bytes[...]
        try await socket.write(slice.span)
    }

    func switchToTunnel(with handler: some HTTPTunnelHandler, protocol name: String) async throws {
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

/// The bytes of the response a connection last sent, kept so the next reuses their allocation.
private final class OutputBuffer: Sendable {
    private let bytes = Mutex([UInt8]())

    /// Removes the buffer, so it can be changed without the lock while a response is sent.
    func take() -> [UInt8] {
        bytes.withLock { bytes in
            let taken = bytes
            bytes = []
            return taken
        }
    }

    func put(_ buffer: [UInt8]) {
        bytes.withLock { $0 = buffer }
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
/// `complete()` ends the sequence. A request being handled finishes; a task waiting
/// for the next request is cancelled. Copies share the same state.
struct HTTPRequestSequence: AsyncSequence, AsyncIteratorProtocol, Sendable {
    typealias Element = HTTPRequest
    private let bytes: AsyncBufferingSequence
    private let remoteAddress: HTTPRequest.Address?
    private let localAddress: HTTPRequest.Address?
    private let decoder: HTTPDecoder
    private let canceller = TaskCanceller()

    init(bytes: AsyncBufferingSequence, decoder: HTTPDecoder, remoteAddress: Socket.Address?, localAddress: Socket.Address?) {
        self.bytes = bytes
        self.decoder = decoder
        self.remoteAddress = remoteAddress.map(HTTPRequest.Address.make)
        self.localAddress = localAddress.map(HTTPRequest.Address.make)
    }

    fileprivate func complete() {
        canceller.cancel()
    }

    func makeAsyncIterator() -> HTTPRequestSequence { self }

    func next() async throws -> HTTPRequest? {
        do {
            var request = try await canceller.run { try await decoder.decodeRequest(from: bytes) }
            if !request.shouldKeepAlive {
                // RFC 9112 §9.6: no further requests are read after `Connection: close`
                canceller.cancel()
            }
            request.remoteAddress = remoteAddress
            request.localAddress = localAddress
            return request
        } catch SocketError.disconnected, is SequenceTerminationError {
            return nil
        } catch is CancellationError where canceller.isCancelled {
            // complete() was called: the sequence ends rather than fails
            return nil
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
