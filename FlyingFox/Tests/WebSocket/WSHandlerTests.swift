//
//  WSHandlerTests.swift
//  FlyingFox
//
//  Created by Simon Whitty on 20/03/2022.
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

struct WSHandlerTests {

    @Test
    func frames_CreateExpectedMessages() throws {
        let handler = MessageFrameWSHandler.make()

        #expect(
            try handler.makeMessage(for: .make(fin: true, opcode: .text, payload: "Hello".data(using: .utf8)!)) == .text("Hello")
        )
        #expect(throws: (any Error).self) {
            try handler.makeMessage(for: .make(fin: true, opcode: .text, payload: Data([0x03, 0xE8])))
        }
        #expect(
            try handler.makeMessage(for: .make(fin: true, opcode: .binary, payload: Data([0x01, 0x02]))) == .data(Data([0x01, 0x02]))
        )
        #expect(
            try handler.makeMessage(for: .make(fin: true, opcode: .ping)) == nil
        )
        #expect(
            try handler.makeMessage(for: .make(fin: true, opcode: .pong)) == nil
        )
    }

    @Test
    func frames_CreatesCloseMessage() throws {
        let handler = MessageFrameWSHandler.make()
        let payload = Data([0x13, 0x87, .ascii("f"), .ascii("i"), .ascii("s"), .ascii("h")])

        #expect(
            try handler.makeMessage(for: .make(fin: true, opcode: .close, payload: payload)) ==
                .close(WSCloseCode(4999, reason: "fish"))
        )
        #expect(
            try handler.makeMessage(for: .make(fin: true, opcode: .close)) ==
                .close(.noStatusReceived)
        )
    }

    @Test
    func messages_CreateExpectedFrames() {
        let handler = MessageFrameWSHandler.make()
        #expect(
            handler.makeFrames(for: .text("Jack of Hearts")) == [
                .make(fin: true, opcode: .text, payload: "Jack of Hearts".data(using: .utf8)!)
            ]
        )
        #expect(
            handler.makeFrames(for: .data(Data([0x01, 0x02]))) == [
                .make(fin: true, opcode: .binary, payload: Data([0x01, 0x02]))
            ]
        )
    }

    @Test
    func messages_AreSplitIntoMultipleFrames() {
        let handler = MessageFrameWSHandler.make(frameSize: 4)

        #expect(
            handler.makeFrames(for: .text("Jack of Hearts")) == [
                .make(fin: false, opcode: .text, payload: "Jack".data(using: .utf8)!),
                .make(fin: false, opcode: .continuation, payload: " of ".data(using: .utf8)!),
                .make(fin: false, opcode: .continuation, payload: "Hear".data(using: .utf8)!),
                .make(fin: true, opcode: .continuation, payload: "ts".data(using: .utf8)!)
            ]
        )
    }

    @Test
    func emptyMessages_AreSentAsOneEmptyFrame() {
        let handler = MessageFrameWSHandler.make()

        #expect(
            handler.makeFrames(for: .text("")) == [
                .make(fin: true, opcode: .text, payload: Data())
            ]
        )
        #expect(
            handler.makeFrames(for: .data(Data())) == [
                .make(fin: true, opcode: .binary, payload: Data())
            ]
        )
    }

    @Test
    func messages_ThrowError_WhenAttemptedToBeConvertedToResponseFrames() {
        let handler = MessageFrameWSHandler.make()
        #expect(throws: MessageFrameWSHandler.FrameError.self) {
            try handler.makeResponseFrames(for: .make(fin: true, opcode: .text, payload: "Lily".data(using: .utf8)!))
        }
    }

    @Test
    func responseFrames() async throws {
        let messages = Messages()
        let handler = MessageFrameWSHandler.make(handler: messages)

        let frames = try await handler.makeFrames(for: [.fish, .ping, .pong, .chips, .close])

        #expect(
            try await messages.input.takeNext() == .text("Fish")
        )

        #expect(
            try await messages.input.takeNext() == .text("Chips")
        )

        #expect(
            try await frames.collectAll() == [.pong, .close]
        )
    }

    @Test
    func ping_IsAnswered_WhileHandlerIgnoresItsInput() async throws {
        let messages = Messages()
        let handler = MessageFrameWSHandler.make(handler: messages)
        let (clientFrames, clientContinuation) = AsyncThrowingStream<WSFrame, any Error>.makeStream()
        defer { clientContinuation.finish() }

        let frames = try await handler.makeFrames(for: clientFrames)
        clientContinuation.yield(.fish)
        clientContinuation.yield(.chips)
        clientContinuation.yield(.ping)

        var iterator = frames.makeAsyncIterator()
        #expect(
            await iterator.next() == .pong
        )
    }

    @Test
    func ping_IsAnswered_AfterMoreMessagesThanCapacity_WhenHandlerCancelsReadingItsInput() async throws {
        let messages = OutputOnly(input: .readFirstThenCancel)
        let handler = MessageFrameWSHandler.make(handler: messages, capacity: 2)
        let (clientFrames, clientContinuation) = AsyncThrowingStream<WSFrame, any Error>.makeStream()
        defer { clientContinuation.finish() }

        let frames = try await handler.makeFrames(for: clientFrames)
        for _ in 0..<5 { clientContinuation.yield(.fish) }
        clientContinuation.yield(.ping)

        var iterator = frames.makeAsyncIterator()
        #expect(
            await iterator.next() == .pong
        )
        // the input was cancelled, not released
        #expect(messages.keepsInput)
    }

    @Test
    func ping_IsAnswered_AfterMoreMessagesThanCapacity_WhenHandlerReleasesItsInput() async throws {
        let handler = MessageFrameWSHandler.make(handler: OutputOnly(input: .release), capacity: 2)
        let (clientFrames, clientContinuation) = AsyncThrowingStream<WSFrame, any Error>.makeStream()
        defer { clientContinuation.finish() }

        let frames = try await handler.makeFrames(for: clientFrames)
        for _ in 0..<5 { clientContinuation.yield(.fish) }
        clientContinuation.yield(.ping)

        var iterator = frames.makeAsyncIterator()
        #expect(
            await iterator.next() == .pong
        )
    }

    @Test
    func ping_IsAnswered_AfterManyMessages_WhenCapacityIsMax_AndHandlerKeepsItsInputUnread() async throws {
        let messages = Messages()
        let handler = MessageFrameWSHandler.make(handler: messages, capacity: .max)
        let (clientFrames, clientContinuation) = AsyncThrowingStream<WSFrame, any Error>.makeStream()
        defer { clientContinuation.finish() }

        let frames = try await handler.makeFrames(for: clientFrames)
        for _ in 0..<100 { clientContinuation.yield(.fish) }
        clientContinuation.yield(.ping)

        var iterator = frames.makeAsyncIterator()
        #expect(
            await iterator.next() == .pong
        )
        // the messages were kept for the handler
        #expect(
            try await messages.input.takeNext() == .text("Fish")
        )
    }

    @Test
    func close_IsEchoed_WhileHandlerIgnoresItsInput() async throws {
        let handler = MessageFrameWSHandler.make()
        let frames = try await handler.makeFrames(for: [.fish, .chips, .close])

        #expect(
            try await frames.collectAll() == [.close]
        )
    }

    @Test
    func frames_End_WhenClientEnds_WhileHandlerIgnoresCancellation() async throws {
        let gate = Gate()
        defer { gate.open() }
        let handler = MessageFrameWSHandler.make(handler: UnfoldingMessages {
            await gate.wait()
            return nil
        })

        let frames = try await handler.makeFrames(for: [.fish])

        #expect(
            try await frames.collectAll() == []
        )
    }

    @Test
    func closeFrame_IsEchoed_AndDeliveredAsFinalMessage() async throws {
        let messages = Messages()
        let handler = MessageFrameWSHandler.make(handler: messages)

        let frames = try await handler.makeFrames(for: [.close])

        #expect(
            try await frames.collectAll() == [.close]
        )
        #expect(
            try await messages.input.collectAll() == [.close(WSCloseCode(1002, reason: "Bye"))]
        )
    }

    @Test
    func clientFrames_AreRead_OnlyAsMessagesAreReceived() async throws {
        let read = Mutex(0)
        let messages = Messages()
        let handler = MessageFrameWSHandler.make(handler: messages, capacity: 2)

        let frames = try await handler.makeFrames(for: AsyncThrowingStream {
            read.withLock { $0 += 1 }
            return .fish
        })

        #expect(
            try await messages.input.takeNext() == .text("Fish")
        )
        // Besides the message received, 2 wait in the buffer and 1 waits for space.
        #expect(await eventually { read.withLock { $0 } == 4 })
        // and no more are read
        try await Task.sleep(seconds: 0.05)
        #expect(read.withLock { $0 } == 4)
        withExtendedLifetime(frames) { }
    }

    @Test
    func messagesOut_ArePulled_OnlyAsFramesAreRead() async throws {
        let pulled = Mutex(0)
        let handler = MessageFrameWSHandler.make(handler: UnfoldingMessages {
            pulled.withLock { $0 += 1 }
            return .text("Hello")
        }, capacity: 2)
        let (clientFrames, clientContinuation) = AsyncThrowingStream<WSFrame, any Error>.makeStream()
        defer { clientContinuation.finish() }

        let frames = try await handler.makeFrames(for: clientFrames)

        var iterator = frames.makeAsyncIterator()
        #expect(
            await iterator.next() == .make(fin: true, opcode: .text, payload: "Hello".data(using: .utf8)!)
        )
        // Besides the frame received, 2 wait in the buffer and 1 waits for space.
        #expect(await eventually { pulled.withLock { $0 } == 4 })
        // and no more are pulled
        try await Task.sleep(seconds: 0.05)
        #expect(pulled.withLock { $0 } == 4)
    }

    @Test
    func responseFramesEnds() async throws {
        let handler = MessageFrameWSHandler.make()
        let frames = try await handler.makeFrames(for: [.ping])

        #expect(
            try await frames.collectAll() == [.pong]
        )
    }

    @Test
    func messagesOut_Ends_WhenCloseMessageIsSent() async throws {
        let messages = Messages()
        let handler = MessageFrameWSHandler.make(handler: messages)
        let (clientFrames, clientContinuation) = AsyncThrowingStream<WSFrame, any Error>.makeStream()
        defer { clientContinuation.finish() }
        let frames = try await handler.makeFrames(for: clientFrames)

        messages.output.yield(.close(.normalClosure))

        #expect(
            try await frames.collectAll() == [.close(code: .normalClosure)]
        )
    }

    @Test
    func messagesOut_YieldsFrames() async throws {
        let messages = Messages()
        let handler = MessageFrameWSHandler.make(handler: messages)
        let (clientFrames, clientContinuation) = AsyncThrowingStream<WSFrame, any Error>.makeStream()

        defer {
            clientContinuation.finish()
            messages.output.finish()
        }

        let frames = try await handler.makeFrames(for: clientFrames)

        messages.output.yield(.text("Hello"))

        var iterator = frames.makeAsyncIterator()
        #expect(
            await iterator.next() == .make(fin: true, opcode: .text, payload: "Hello".data(using: .utf8)!)
        )
    }
}

extension MessageFrameWSHandler {

    static func make(handler: some WSMessageHandler = Messages(),
                     frameSize: Int = 1024,
                     capacity: Int = 16) -> Self {
        MessageFrameWSHandler(handler: handler,
                              frameSize: frameSize,
                              capacity: capacity)
    }

    func makeFrames(for frames: [WSFrame]) async throws -> AsyncStream<WSFrame> {
        try await makeFrames(for: .make(frames))
    }
}

// Produces each outgoing message when asked for it, as a handler that must
// wait for a message to be sent before producing the next one would.
private struct UnfoldingMessages: WSMessageHandler {

    let next: @Sendable () async -> WSMessage?

    func makeMessages(for client: AsyncStream<WSMessage>) async throws -> AsyncStream<WSMessage> {
        AsyncStream(unfolding: next)
    }
}

// Keeps its output open, and stops reading its input as a broadcast-only
// handler would.
private final class OutputOnly: WSMessageHandler {

    enum Input {
        // reads the first message, then cancels the task reading the input,
        // but keeps the input, so only the cancellation ends it
        case readFirstThenCancel
        // never reads the input, and does not keep it
        case release
    }

    let input: Input
    let output = AsyncStream<WSMessage>.makeStream()
    private let kept = Mutex<AsyncStream<WSMessage>?>(nil)

    var keepsInput: Bool {
        kept.withLock { $0 != nil }
    }

    init(input: Input) {
        self.input = input
    }

    func makeMessages(for client: AsyncStream<WSMessage>) async throws -> AsyncStream<WSMessage> {
        switch input {
        case .readFirstThenCancel:
            kept.withLock { $0 = client }
            Task {
                for await _ in client {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
        case .release:
            break
        }
        return output.stream
    }
}

// Whether `condition` holds within a second.
private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<200 {
        if condition() { return true }
        try? await Task.sleep(seconds: 0.005)
    }
    return condition()
}

// Suspends its waiters, ignoring cancellation, until it is opened.
private final class Gate: Sendable {

    private let state = Mutex((isOpen: false, waiters: [CheckedContinuation<Void, Never>]()))

    func wait() async {
        await withCheckedContinuation { continuation in
            let isOpen = state.withLock {
                if !$0.isOpen { $0.waiters.append(continuation) }
                return $0.isOpen
            }
            if isOpen { continuation.resume() }
        }
    }

    func open() {
        let waiters = state.withLock { state in
            state.isOpen = true
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.resume() }
    }
}

final class Messages: WSMessageHandler, @unchecked Sendable {

    var input: AsyncStream<WSMessage>!
    var output: AsyncStream<WSMessage>.Continuation!

    func makeMessages(for request: AsyncStream<WSMessage>) async throws -> AsyncStream<WSMessage> {
        self.input = request
        return AsyncStream<WSMessage> {
            self.output = $0
        }
    }
}
