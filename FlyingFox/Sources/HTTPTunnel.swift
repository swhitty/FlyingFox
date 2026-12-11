//
//  HTTPTunnel.swift
//  FlyingFox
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

/// A connection handed to an ``HTTPTunnelHandler`` once the response head is written.
///
/// The connection stays owned by the server, which closes it when the handler returns.
/// Reads go through ``bytes`` only, so bytes the client sent along with its request are
/// never skipped or reordered.
public struct HTTPTunnel: Sendable {

    private let socket: AsyncSocket
    private let buffer: AsyncBufferingSequence<AsyncSocketReadSequence>

    init(socket: AsyncSocket, bytes: AsyncBufferingSequence<AsyncSocketReadSequence>) {
        self.socket = socket
        self.buffer = bytes
    }

    /// What the client sends after its request, beginning with any bytes already read past it.
    /// The sequence ends when the client closes the connection.
    public var bytes: some AsyncBufferedSequence<UInt8> {
        Bytes(base: buffer)
    }

    /// Writes data to the client, suspending until the socket has accepted all of it.
    public func write(_ data: Data) async throws {
        try await socket.write(data)
    }

    /// Sets an option on the connection's socket, such as its send buffer size.
    public func setValue<O: SocketOption>(_ value: O.Value, for option: O) throws {
        try socket.socket.setValue(value, for: option)
    }
}

extension HTTPTunnel {

    /// The connection's buffered bytes, ending rather than throwing when the client disconnects.
    struct Bytes<Base: AsyncBufferedSequence>: AsyncBufferedSequence where Base.Element == UInt8 {
        typealias Element = UInt8

        let base: Base

        func makeAsyncIterator() -> Iterator {
            Iterator(base: base.makeAsyncIterator())
        }

        struct Iterator: AsyncBufferedIteratorProtocol {
            var base: Base.AsyncIterator

            @concurrent mutating func next() async throws -> UInt8? {
                do {
                    return try await base.next()
                } catch SocketError.disconnected {
                    return nil
                }
            }

            mutating func nextBuffer(suggested count: Int) async throws -> Base.AsyncIterator.Buffer? {
                do {
                    return try await base.nextBuffer(suggested: count)
                } catch SocketError.disconnected {
                    return nil
                }
            }
        }
    }
}
