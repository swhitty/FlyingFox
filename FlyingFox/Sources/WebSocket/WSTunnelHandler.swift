//
//  WSTunnelHandler.swift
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

/// Runs a ``WSHandler`` over an ``HTTPTunnel``: a WebSocket is a tunnel with a frame
/// codec on top (RFC 6455 §5).
struct WSTunnelHandler: HTTPTunnelHandler {

    let handler: any WSHandler

    /// The largest payload accepted in a client frame. A larger frame fails the stream.
    let maxFrameSize: Int

    func handleTunnel(_ tunnel: HTTPTunnel) async throws {
        // Client frames must be masked (RFC 6455 §5.1) and no larger than maxFrameSize;
        // a frame that is not fails the stream. MessageFrameWSHandler responds with a
        // 1002 or 1009 close frame; custom handlers own their error handling.
        let client = AsyncThrowingStream.decodingClientFrames(from: tunnel.bytes, maxPayloadSize: maxFrameSize)
        let server = try await handler.makeFrames(for: client)
        for await frame in server {
            try await tunnel.write(WSFrameEncoder.encodeFrame(frame))
        }
    }
}
