//
//  AsyncStream+WSFrameTests.swift
//  FlyingFox
//
//  Created by Simon Whitty on 18/03/2022.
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
import Testing
#if !canImport(Darwin)
import Synchronization
#endif

struct WSFrameSequenceTests {

    @Test
    func sequenceDecodesFramesFromBytes() async throws {
        #expect(
            try await AsyncThrowingStream.make([.fish, .chips, .close]).collectAll() == [
                .fish, .chips, .close
            ]
        )
        #expect(
            try await AsyncThrowingStream.make([.close]).collectAll() == [.close]
        )
        // Decoding preserves the mask of a masked frame (RFC 6455 §5.1) while
        // storing the payload unmasked.
        #expect(
            try await AsyncThrowingStream.make([.fish.masked()]).collectAll() == [.fish.masked()]
        )
        #expect(
            try await AsyncThrowingStream.make([]).collectAll() == []
        )
    }

    @Test
    func clientSequence_DeliversMaskedFramesUnmasked() async throws {
        // Masked client frames reach handlers with the payload decoded and the
        // mask cleared (RFC 6455 §5.1); a clean disconnect ends the stream
        // without error.
        #expect(
            try await AsyncThrowingStream.makeClient([.fish.masked(), .chips.masked()]).collectAll() == [
                .fish, .chips
            ]
        )
        #expect(
            try await AsyncThrowingStream.makeClient([]).collectAll() == []
        )
    }

    @Test
    func clientSequence_RejectsUnmaskedFrames() async {
        // RFC 6455 §5.1: an unmasked client frame fails the stream — the error
        // must not be normalized away like a disconnect.
        await #expect(throws: WSFrameEncoder.Error.self) {
            try await AsyncThrowingStream.makeClient([.fish]).collectAll()
        }
    }

    @Test
    func clientSequence_RejectsOversizedFrames() async throws {
        let frames: [WSFrame] = [.fish.masked(), .chips.masked()]
        #expect(
            try await AsyncThrowingStream.makeClient(frames, maxPayloadSize: 5).collectAll() == [.fish, .chips]
        )
        await #expect(throws: WSFrameEncoder.Error.self) {
            try await AsyncThrowingStream.makeClient(frames, maxPayloadSize: 4).collectAll()
        }
    }

    @Test
    func protocolFrames_CloseStream_WithErrorsCloseCode() async throws {
        let (stream, continuation) = AsyncThrowingStream<WSFrame, any Error>.makeStream()

        continuation.yield(.fish)
        continuation.finish(throwing: WSFrameEncoder.Error("Too Big", closeCode: .messageTooBig))

        #expect(
            try await AsyncStream.protocolFrames(from: stream).collectAll() == [
                .fish, .close(code: .messageTooBig)
            ]
        )
    }

    @Test
    func protocolFrames_CallOnTermination_WhenReleasedBeforeTheEnd() async throws {
        let terminated = Mutex(false)
        var frames: AsyncStream<WSFrame>? = AsyncStream.protocolFrames(from: AsyncThrowingStream.make([.fish, .chips])) {
            terminated.withLock { $0 = true }
        }
        var iterator = frames?.makeAsyncIterator()

        #expect(
            await iterator?.next() == .fish
        )
        #expect(terminated.withLock { !$0 })

        iterator = nil
        frames = nil
        #expect(terminated.withLock { $0 })
    }

    @Test
    func protocolFrames_CallOnTermination_WhenReadToTheEnd() async throws {
        let terminated = Mutex(false)
        let frames = AsyncStream.protocolFrames(from: AsyncThrowingStream.make([.fish])) {
            terminated.withLock { $0 = true }
        }

        #expect(
            try await frames.collectAll() == [.fish]
        )
        #expect(terminated.withLock { $0 })
    }

    @Test
    func protocolFrames_CatchErrors_AndCloseStream() async throws {
        let (stream, continuation) = AsyncThrowingStream<WSFrame, any Error>.makeStream()

        continuation.yield(.fish)
        continuation.yield(.chips)
        continuation.finish(throwing: SocketError.unsupportedAddress)

        #expect(
            try await AsyncStream.protocolFrames(from: stream).collectAll() == [
                .fish, .chips, .close(message: "Protocol Error")
            ]
        )
    }
}

extension WSFrame {
    static let fish = WSFrame.make(payload: "Fish".data(using: .utf8)!)
    static let chips = WSFrame.make(payload: "Chips".data(using: .utf8)!)
    static let close = WSFrame.close(message: "Bye")
    static let ping = WSFrame.make(opcode: .ping)
    static let pong = WSFrame.make(opcode: .pong)
}

extension AsyncThrowingStream where Element == WSFrame, Failure == any Error {
    static func make(_ frames: [WSFrame]) -> Self {
        let bytes = ConsumingAsyncSequence(frames.flatMap(WSFrameEncoder.encodeFrame))
        return AsyncThrowingStream.decodingFrames(from: bytes)
    }

    static func makeClient(_ frames: [WSFrame], maxPayloadSize: Int = .max) -> Self {
        let bytes = ConsumingAsyncSequence(frames.flatMap(WSFrameEncoder.encodeFrame))
        return AsyncThrowingStream.decodingClientFrames(from: bytes, maxPayloadSize: maxPayloadSize)
    }
}

extension AsyncSequence {
    @concurrent func collectAll() async throws -> [Element] {
        let collect = collectUntil { _ in false }
        var iterator = collect.makeAsyncIterator()
        return try await iterator.next() ?? []
    }
}
