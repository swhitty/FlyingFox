//
//  AsyncBufferingSequenceTests.swift
//  FlyingFox
//
//  Created by Simon Whitty on 11/12/2026.
//  Copyright © 2026 Simon Whitty. All rights reserved.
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

@testable import FlyingSocks
import Foundation
import Testing
#if !canImport(Darwin)
import Synchronization
#endif

struct AsyncBufferingSequenceTests {

    @Test
    func next_returnsBufferedElements_withoutReadingSource() async throws {
        let script = Script([.chunk([1, 2, 3])])
        var iterator = AsyncBufferingSequence(ScriptedSource(script)).makeAsyncIterator()

        #expect(try await iterator.next() == 1)
        #expect(try await iterator.next() == 2)
        #expect(try await iterator.next() == 3)
        #expect(script.requests == [4096])
    }

    @Test
    func next_refillsFromSource() async throws {
        let script = Script([.chunk([1]), .chunk([2, 3])])
        var iterator = AsyncBufferingSequence(ScriptedSource(script), bufferSize: 16).makeAsyncIterator()

        #expect(try await iterator.next() == 1)
        #expect(try await iterator.next() == 2)
        #expect(try await iterator.next() == 3)
        #expect(script.requests == [16, 16])
    }

    @Test
    func nextBuffer_returnsBufferedElements_withoutReadingSource() async throws {
        let script = Script([.chunk([1, 2, 3, 4, 5])])
        var iterator = AsyncBufferingSequence(ScriptedSource(script)).makeAsyncIterator()

        #expect(try await iterator.nextBuffer(suggested: 2) == [1, 2])
        #expect(try await iterator.nextBuffer(suggested: 2) == [3, 4])
        #expect(try await iterator.nextBuffer(suggested: 2) == [5])
        #expect(try await iterator.nextBuffer(suggested: 0) == [])
        #expect(script.requests == [4096])
    }

    @Test
    func nextBuffer_returnsWhatHasArrived_whenMoreIsSuggested() async throws {
        let script = Script([.chunk([1]), .chunk([2])])
        var iterator = AsyncBufferingSequence(ScriptedSource(script), bufferSize: 16).makeAsyncIterator()

        #expect(try await iterator.nextBuffer(suggested: 32) == [1])
        #expect(try await iterator.nextBuffer(suggested: 32) == [2])
        #expect(script.requests == [16, 16])
    }

    @Test
    func scanBuffer_growsBuffer_whenItIsFull() async throws {
        let bytes = [UInt8](repeating: 1, count: 4096)
        let script = Script([.chunk(bytes), .chunk(bytes), .chunk([0])])
        let sequence = AsyncBufferingSequence(ScriptedSource(script))

        #expect(try await sequence.scanToZero()?.count == 8192)
        #expect(script.requests.allSatisfy { $0 > 1024 && $0 <= 4096 })
    }

    @Test
    func iterators_shareBuffer() async throws {
        let script = Script([.chunk([1, 2, 3, 4])])
        let sequence = AsyncBufferingSequence(ScriptedSource(script))

        var first = sequence.makeAsyncIterator()
        #expect(try await first.next() == 1)
        var second = sequence.makeAsyncIterator()
        #expect(try await second.nextBuffer(suggested: 2) == [2, 3])
        #expect(try await first.next() == 4)
        #expect(script.requests == [4096])
    }

    @Test
    func next_returnsNil_afterSourceEnds() async throws {
        let script = Script([.chunk([1])])
        var iterator = AsyncBufferingSequence(ScriptedSource(script)).makeAsyncIterator()

        #expect(try await iterator.next() == 1)
        #expect(try await iterator.next() == nil)
        #expect(try await iterator.next() == nil)
        #expect(try await iterator.nextBuffer(suggested: 2) == nil)
        // the source is not read again once it has ended
        #expect(script.requests == [4096, 4096])
    }

    @Test
    func emptyChunk_endsSequence() async throws {
        let script = Script([.chunk([]), .chunk([1])])
        var iterator = AsyncBufferingSequence(ScriptedSource(script)).makeAsyncIterator()

        #expect(try await iterator.next() == nil)
        #expect(try await iterator.nextBuffer(suggested: 2) == nil)
        #expect(script.requests == [4096])
    }

    @Test
    func sourceError_isThrown_thenSourceIsReadAgain() async throws {
        let script = Script([.chunk([1]), .failure, .chunk([2])])
        var iterator = AsyncBufferingSequence(ScriptedSource(script)).makeAsyncIterator()

        #expect(try await iterator.next() == 1)
        await #expect(throws: SocketError.disconnected) {
            try await iterator.next()
        }
        #expect(try await iterator.nextBuffer(suggested: 2) == [2])
        #expect(try await iterator.next() == nil)
    }

    @Test
    func cancellation_isThrown_thenSourceIsReadAgain() async throws {
        // an empty read is tried once more before waiting
        let script = Script([.suspend, .suspend, .chunk([1])])
        let sequence = AsyncBufferingSequence(ScriptedSource(script), readAgains: 1...1)

        let task = Task {
            var iterator = sequence.makeAsyncIterator()
            return try await iterator.next()
        }
        await script.waitForRequests(2)
        task.cancel()
        await #expect(throws: CancellationError.self) {
            try await task.value
        }

        var iterator = sequence.makeAsyncIterator()
        #expect(try await iterator.next() == 1)
    }

    @Test
    func emptyRead_isTriedAgain_beforeWaiting() async throws {
        let script = Script([.suspend, .chunk([1])])
        let sequence = AsyncBufferingSequence(ScriptedSource(script), readAgains: 1...1)

        // waiting for the scripted source would outlast the timeout
        let task = Task(timeout: 5) {
            var iterator = sequence.makeAsyncIterator()
            return try await iterator.next()
        }
        #expect(try await task.value == 1)
        #expect(script.requests.count == 2)
    }

    @Test
    func emptyRead_waitsAtOnce_whenNoReadAgainIsAllowed() async throws {
        let script = Script([.suspend, .chunk([1])])
        let sequence = AsyncBufferingSequence(ScriptedSource(script), readAgains: 0...0)

        let reads = try await sequence.readsBeforeWaiting(script)

        #expect(reads == 1)
    }

    @Test
    func emptyRead_isTriedAgainMoreOften_afterReadAgainFindsBytes() async throws {
        let script = Script([.suspend, .chunk([1])] + Array(repeating: .suspend, count: 12))
        let sequence = AsyncBufferingSequence(ScriptedSource(script), readAgains: 1...4)

        // the read again finds the byte
        var iterator = sequence.makeAsyncIterator()
        #expect(try await iterator.next() == 1)
        #expect(script.requests.count == 2)

        // so the next empty read is tried again as many times as allowed
        #expect(try await sequence.readsBeforeWaiting(script) == 5)
        // and half as many after each wait where they all missed
        #expect(try await sequence.readsBeforeWaiting(script) == 3)
        #expect(try await sequence.readsBeforeWaiting(script) == 2)
        #expect(try await sequence.readsBeforeWaiting(script) == 2)
    }

    @Test
    func scanBuffer_returnsResult_withoutReadingSource() async throws {
        let script = Script([.chunk([1, 2, 0, 3])])
        let sequence = AsyncBufferingSequence(ScriptedSource(script))
        var iterator = sequence.makeAsyncIterator()
        #expect(try await iterator.next() == 1)

        #expect(try await sequence.scanToZero() == [2])
        #expect(try await iterator.next() == 3)
        #expect(script.requests == [4096])
    }

    @Test
    func scanBuffer_refillsKeepingElements_untilResult() async throws {
        let script = Script([.chunk([9, 1]), .chunk([2]), .chunk([3, 0, 4])])
        let sequence = AsyncBufferingSequence(ScriptedSource(script))
        var iterator = sequence.makeAsyncIterator()
        #expect(try await iterator.next() == 9)

        #expect(try await sequence.scanToZero() == [1, 2, 3])
        #expect(try await iterator.next() == 4)
        #expect(try await iterator.next() == nil)
    }

    @Test
    func scanBuffer_isComplete_whenSourceEnds() async throws {
        let script = Script([.chunk([1, 2])])
        let sequence = AsyncBufferingSequence(ScriptedSource(script))

        // without a zero the scan only finishes once the source has ended
        var result = [UInt8]()
        let isFound = try await sequence.scanBuffer { buffer, isComplete in
            guard isComplete else { return nil }
            result = Array(copying: buffer)
            return buffer.count
        }
        #expect(isFound)
        #expect(result == [1, 2])
        var iterator = sequence.makeAsyncIterator()
        #expect(try await iterator.next() == nil)
    }

    @Test
    func scanBuffer_returnsNil_whenSourceEndsWithoutResult() async throws {
        let script = Script([.chunk([1, 2])])
        let sequence = AsyncBufferingSequence(ScriptedSource(script))

        #expect(try await sequence.scanToZero() == nil)
        // elements the scan did not consume are still there
        var iterator = sequence.makeAsyncIterator()
        #expect(try await iterator.nextBuffer(suggested: 4) == [1, 2])
    }

    @Test
    func scanBuffer_throwsErrors() async throws {
        let script = Script([.chunk([1]), .failure, .chunk([0])])
        let sequence = AsyncBufferingSequence(ScriptedSource(script))

        await #expect(throws: SocketError.disconnected) {
            try await sequence.scanToZero()
        }
        await #expect(throws: CancellationError.self) {
            try await sequence.scanBuffer { _, _ in
                throw CancellationError()
            }
        }
        // neither error consumed anything
        #expect(try await sequence.scanToZero() == [1])
    }

    @Test
    func socket_waitsForBytes() async throws {
        let (s1, s2) = try await AsyncSocket.makePair()
        let read = Task {
            var iterator = AsyncBufferingSequence(s2).makeAsyncIterator()
            return try await iterator.nextBuffer(suggested: 8)
        }
        try await s2.waitUntilSuspended()
        try await s1.write(Data([1, 2, 3]))

        #expect(try await read.value == [1, 2, 3])
        try await s1.close()
        try await s2.close()
    }

    @Test
    func socket_keepsBytes_whenScanNeedsMore() async throws {
        let (s1, s2) = try await AsyncSocket.makePair()
        let sequence = AsyncBufferingSequence(s2)
        try await s1.write(Data([1, 2]))

        let scan = Task { try await sequence.scanToZero() }
        try await s2.waitUntilSuspended()
        try await s1.write(Data([3, 0, 4]))

        #expect(try await scan.value == [1, 2, 3])
        var iterator = sequence.makeAsyncIterator()
        #expect(try await iterator.next() == 4)
        try await s1.close()
        try await s2.close()
    }

    @Test
    func socket_readsEveryByte_whenMoreThanBuffer() async throws {
        let (s1, s2) = try await AsyncSocket.makePair()
        // longer than several reads, and an exact multiple of one so the last read fills the span
        let sent = (0..<(4096 * 8)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) }
        let write = Task {
            try await s1.write(Data(sent))
            try await s1.close()
        }

        var received = [UInt8]()
        var iterator = AsyncBufferingSequence(s2).makeAsyncIterator()
        while received.count < sent.count, let bytes = try await iterator.nextBuffer(suggested: 1000) {
            received.append(contentsOf: bytes)
        }
        #expect(received == sent)
        try await write.value
        await #expect(throws: SocketError.disconnected) {
            try await iterator.next()
        }
        try await s2.close()
    }

    @Test
    func socket_canBeReadAgain_afterCancellation() async throws {
        let (s1, s2) = try await AsyncSocket.makePair()
        let sequence = AsyncBufferingSequence(s2)
        let read = Task {
            var iterator = sequence.makeAsyncIterator()
            return try await iterator.next()
        }
        try await s2.waitUntilSuspended()
        read.cancel()
        await #expect(throws: CancellationError.self) {
            try await read.value
        }

        try await s1.write(Data([1]))
        var iterator = sequence.makeAsyncIterator()
        #expect(try await iterator.next() == 1)
        try await s1.close()
        try await s2.close()
    }

    @Test
    func socket_doesNotChangeBytesAlreadyReturned() async throws {
        let (s1, s2) = try await AsyncSocket.makePair()
        var iterator = AsyncBufferingSequence(s2).makeAsyncIterator()

        try await s1.write(Data([1, 2, 3]))
        let first = try await iterator.nextBuffer(suggested: 8)
        try await s1.write(Data([7, 8, 9]))
        let second = try await iterator.nextBuffer(suggested: 8)

        #expect(first == [1, 2, 3])
        #expect(second == [7, 8, 9])
        try await s1.close()
        try await s2.close()
    }

#if os(macOS) || os(Linux) || os(Windows)
    @Test
    func concurrentRead_duringRefill_isFatal() async {
        await #expect(processExitsWith: .failure) {
            let script = Script([.suspend, .suspend])
            let sequence = AsyncBufferingSequence(ScriptedSource(script), readAgains: 1...1)
            let task = Task {
                var iterator = sequence.makeAsyncIterator()
                return try await iterator.next()
            }
            await script.waitForRequests(1)
            var iterator = sequence.makeAsyncIterator()
            _ = try await iterator.next()
            task.cancel()
        }
    }
#endif

}

private extension AsyncBufferingSequence {

    /// Reads until the sequence waits for its source, then cancels the wait.
    /// - Returns: How many times the source was read.
    func readsBeforeWaiting(_ script: Script) async throws -> Int {
        let before = script.requests.count
        let waits = script.waits
        let task = Task {
            var iterator = makeAsyncIterator()
            return try await iterator.next()
        }
        await script.waitForWaits(waits + 1)
        task.cancel()
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
        return script.requests.count - before
    }

    /// Consumes up to and including the first zero, returning the bytes before it.
    func scanToZero() async throws -> [UInt8]? {
        var result: [UInt8]?
        let isFound = try await scanBuffer { buffer, _ in
            guard let zero = buffer.indices.first(where: { buffer[$0] == 0 }) else { return nil }
            result = Array(copying: buffer.extracting(..<zero))
            return zero + 1
        }
        #expect(isFound == (result != nil))
        return result
    }
}

/// The steps a `ScriptedSource` takes, one for each read, and the reads it has seen.
private final class Script: Sendable {

    enum Step: Sendable {
        case chunk([UInt8])
        case failure
        /// Suspends until the reading task is cancelled.
        case suspend
    }

    private let state: Mutex<(steps: [Step], requests: [Int], waits: Int)>

    init(_ steps: [Step]) {
        self.state = Mutex((steps, [], 0))
    }

    /// The capacity offered by each read so far.
    var requests: [Int] {
        state.withLock { $0.requests }
    }

    func nextStep(capacity: Int) -> Step? {
        state.withLock {
            $0.requests.append(capacity)
            return $0.steps.isEmpty ? nil : $0.steps.removeFirst()
        }
    }

    func waitForRequests(_ count: Int) async {
        while requests.count < count {
            await Task.yield()
        }
    }

    /// How many times the source has been waited for.
    var waits: Int {
        state.withLock { $0.waits }
    }

    func addWait() {
        state.withLock { $0.waits += 1 }
    }

    func waitForWaits(_ count: Int) async {
        while waits < count {
            await Task.yield()
        }
    }
}

private struct ScriptedSource: AsyncByteSource {

    let script: Script

    init(_ script: Script) {
        self.script = script
    }

    func read(into span: inout OutputSpan<UInt8>) throws -> Bool {
        switch script.nextStep(capacity: span.freeCapacity) {
        case .chunk(let bytes):
            for byte in bytes {
                span.append(byte)
            }
            return true
        case .failure:
            throw SocketError.disconnected
        case .suspend:
            return false
        case .none:
            return true
        }
    }

    func waitUntilReady() async throws {
        script.addWait()
        try await Task.sleep(nanoseconds: 60_000_000_000)
    }
}

private extension Array where Element == UInt8 {

    init(copying span: Span<UInt8>) {
        self = span.indices.map { span[$0] }
    }
}
