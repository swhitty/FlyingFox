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
    func next_returnsBufferedElements_withoutReadingBase() async throws {
        let script = Script([.chunk([1, 2, 3])])
        var iterator = AsyncBufferingSequence(ScriptedSequence(script)).makeAsyncIterator()

        #expect(try await iterator.next() == 1)
        #expect(try await iterator.next() == 2)
        #expect(try await iterator.next() == 3)
        #expect(script.requests == [4096])
    }

    @Test
    func next_refillsFromBase() async throws {
        let script = Script([.chunk([1]), .chunk([2, 3])])
        var iterator = AsyncBufferingSequence(ScriptedSequence(script), suggestedBufferSize: 16).makeAsyncIterator()

        #expect(try await iterator.next() == 1)
        #expect(try await iterator.next() == 2)
        #expect(try await iterator.next() == 3)
        #expect(script.requests == [16, 16])
    }

    @Test
    func nextBuffer_returnsBufferedElements_withoutReadingBase() async throws {
        let script = Script([.chunk([1, 2, 3, 4, 5])])
        var iterator = AsyncBufferingSequence(ScriptedSequence(script)).makeAsyncIterator()

        #expect(try await iterator.nextBuffer(suggested: 2) == [1, 2])
        #expect(try await iterator.nextBuffer(suggested: 2) == [3, 4])
        #expect(try await iterator.nextBuffer(suggested: 2) == [5])
        #expect(try await iterator.nextBuffer(suggested: 0) == [])
        #expect(script.requests == [4096])
    }

    @Test
    func nextBuffer_requestsLargerOfCountAndBufferSize() async throws {
        let script = Script([.chunk([1]), .chunk([2])])
        var iterator = AsyncBufferingSequence(ScriptedSequence(script), suggestedBufferSize: 16).makeAsyncIterator()

        #expect(try await iterator.nextBuffer(suggested: 2) == [1])
        #expect(try await iterator.nextBuffer(suggested: 32) == [2])
        #expect(script.requests == [16, 32])
    }

    @Test
    func iterators_shareBuffer() async throws {
        let script = Script([.chunk([1, 2, 3, 4])])
        let sequence = AsyncBufferingSequence(ScriptedSequence(script))

        var first = sequence.makeAsyncIterator()
        #expect(try await first.next() == 1)
        var second = sequence.makeAsyncIterator()
        #expect(try await second.nextBuffer(suggested: 2) == [2, 3])
        #expect(try await first.next() == 4)
        #expect(script.requests == [4096])
    }

    @Test
    func next_returnsNil_afterBaseEnds() async throws {
        let script = Script([.chunk([1])])
        var iterator = AsyncBufferingSequence(ScriptedSequence(script)).makeAsyncIterator()

        #expect(try await iterator.next() == 1)
        #expect(try await iterator.next() == nil)
        #expect(try await iterator.next() == nil)
        #expect(try await iterator.nextBuffer(suggested: 2) == nil)
        // the base is not read again once it has ended
        #expect(script.requests == [4096, 4096])
    }

    @Test
    func emptyChunk_endsSequence() async throws {
        let script = Script([.chunk([]), .chunk([1])])
        var iterator = AsyncBufferingSequence(ScriptedSequence(script)).makeAsyncIterator()

        #expect(try await iterator.next() == nil)
        #expect(try await iterator.nextBuffer(suggested: 2) == nil)
        #expect(script.requests == [4096])
    }

    @Test
    func baseError_isThrown_thenBaseIsReadAgain() async throws {
        let script = Script([.chunk([1]), .failure, .chunk([2])])
        var iterator = AsyncBufferingSequence(ScriptedSequence(script)).makeAsyncIterator()

        #expect(try await iterator.next() == 1)
        await #expect(throws: SocketError.disconnected) {
            try await iterator.next()
        }
        #expect(try await iterator.nextBuffer(suggested: 2) == [2])
        #expect(try await iterator.next() == nil)
    }

    @Test
    func cancellation_isThrown_thenBaseIsReadAgain() async throws {
        let script = Script([.suspend, .chunk([1])])
        let sequence = AsyncBufferingSequence(ScriptedSequence(script))

        let task = Task {
            var iterator = sequence.makeAsyncIterator()
            return try await iterator.next()
        }
        await script.waitForRequests(1)
        task.cancel()
        await #expect(throws: CancellationError.self) {
            try await task.value
        }

        var iterator = sequence.makeAsyncIterator()
        #expect(try await iterator.next() == 1)
    }

    @Test
    func scanBuffer_returnsResult_withoutReadingBase() async throws {
        let script = Script([.chunk([1, 2, 0, 3])])
        let sequence = AsyncBufferingSequence(ScriptedSequence(script))
        var iterator = sequence.makeAsyncIterator()
        #expect(try await iterator.next() == 1)

        #expect(try await sequence.scanToZero() == [2])
        #expect(try await iterator.next() == 3)
        #expect(script.requests == [4096])
    }

    @Test
    func scanBuffer_refillsKeepingElements_untilResult() async throws {
        let script = Script([.chunk([9, 1]), .chunk([2]), .chunk([3, 0, 4])])
        let sequence = AsyncBufferingSequence(ScriptedSequence(script))
        var iterator = sequence.makeAsyncIterator()
        #expect(try await iterator.next() == 9)

        #expect(try await sequence.scanToZero() == [1, 2, 3])
        #expect(try await iterator.next() == 4)
        #expect(try await iterator.next() == nil)
    }

    @Test
    func scanBuffer_isComplete_whenBaseEnds() async throws {
        let script = Script([.chunk([1, 2])])
        let sequence = AsyncBufferingSequence(ScriptedSequence(script))

        // without a zero the scan only finishes once the base has ended
        var result = [UInt8]()
        let isFound = try await sequence.scanBuffer { buffer, isComplete in
            guard isComplete else { return nil }
            result = Array(buffer)
            return buffer.count
        }
        #expect(isFound)
        #expect(result == [1, 2])
        var iterator = sequence.makeAsyncIterator()
        #expect(try await iterator.next() == nil)
    }

    @Test
    func scanBuffer_returnsNil_whenBaseEndsWithoutResult() async throws {
        let script = Script([.chunk([1, 2])])
        let sequence = AsyncBufferingSequence(ScriptedSequence(script))

        #expect(try await sequence.scanToZero() == nil)
        // elements the scan did not consume are still there
        var iterator = sequence.makeAsyncIterator()
        #expect(try await iterator.nextBuffer(suggested: 4) == [1, 2])
    }

    @Test
    func scanBuffer_throwsErrors() async throws {
        let script = Script([.chunk([1]), .failure, .chunk([0])])
        let sequence = AsyncBufferingSequence(ScriptedSequence(script))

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

#if os(macOS) || os(Linux) || os(Windows)
    @Test
    func concurrentRead_duringRefill_isFatal() async {
        await #expect(processExitsWith: .failure) {
            let script = Script([.suspend])
            let sequence = AsyncBufferingSequence(ScriptedSequence(script))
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

    /// Consumes up to and including the first zero, returning the bytes before it.
    func scanToZero() async throws -> [UInt8]? {
        var result: [UInt8]?
        let isFound = try await scanBuffer { buffer, _ in
            guard let zero = buffer.firstIndex(of: 0) else { return nil }
            result = Array(buffer[..<zero])
            return zero - buffer.startIndex + 1
        }
        #expect(isFound == (result != nil))
        return result
    }
}

/// The steps a `ScriptedSequence` takes, one for each read of its iterator, and the reads it has seen.
private final class Script: Sendable {

    enum Step: Sendable {
        case chunk([UInt8])
        case failure
        /// Suspends until the reading task is cancelled.
        case suspend
    }

    private let state: Mutex<(steps: [Step], requests: [Int])>

    init(_ steps: [Step]) {
        self.state = Mutex((steps, []))
    }

    /// The count suggested by each read so far.
    var requests: [Int] {
        state.withLock { $0.requests }
    }

    func nextStep(suggested count: Int) -> Step? {
        state.withLock {
            $0.requests.append(count)
            return $0.steps.isEmpty ? nil : $0.steps.removeFirst()
        }
    }

    func waitForRequests(_ count: Int) async {
        while requests.count < count {
            await Task.yield()
        }
    }
}

private struct ScriptedSequence: AsyncBufferedSequence {
    typealias Element = UInt8

    let script: Script

    init(_ script: Script) {
        self.script = script
    }

    func makeAsyncIterator() -> Iterator {
        Iterator(script: script)
    }

    struct Iterator: AsyncBufferedIteratorProtocol {
        let script: Script

        mutating func next() async throws -> UInt8? {
            try await nextBuffer(suggested: 1)?.first
        }

        mutating func nextBuffer(suggested count: Int) async throws -> [UInt8]? {
            switch script.nextStep(suggested: count) {
            case .chunk(let bytes):
                return bytes
            case .failure:
                throw SocketError.disconnected
            case .suspend:
                try await Task.sleep(nanoseconds: 60_000_000_000)
                return nil
            case .none:
                return nil
            }
        }
    }
}
