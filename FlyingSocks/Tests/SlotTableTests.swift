//
//  SlotTableTests.swift
//  FlyingFox
//
//  Created by Simon Whitty on 18/12/2026.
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
import Testing

struct SlotTableTests {

    @Test
    func add_KeepsReaderAndWriter() async throws {
        try await withWaiters { reader, readerID, writer, _ in
            var table = SlotTable()
            let isEmpty = table.isEmpty
            #expect(isEmpty)

            table.add(Waiter(reader, id: readerID, events: .read), for: .validMock)
            let events = table.events(for: .validMock)
            #expect(events == .read)

            table.add(Waiter(writer, id: .init(), events: .write), for: .validMock)
            let events2 = table.events(for: .validMock)
            #expect(events2 == [.read, .write])
            let events3 = table.events(for: .invalid)
            #expect(events3 == [])
            let isEmpty2 = table.isEmpty
            #expect(!isEmpty2)

            table.removeAll(with: .success(()))
            let isEmpty3 = table.isEmpty
            #expect(isEmpty3)
        }
    }

    @Test
    func take_ReturnsWaitersForEvents() async throws {
        try await withWaiters { reader, _, writer, _ in
            var table = SlotTable()
            table.add(Waiter(reader, id: .init(), events: .read), for: .validMock)
            table.add(Waiter(writer, id: .init(), events: .write), for: .validMock)

            let other = table.take(.read, for: .invalid)
            let events = other.events
            #expect(events == [])
            other.resume(with: .success(()))

            let read = table.take(.read, for: .validMock)
            let events2 = read.events
            #expect(events2 == .read)
            let events3 = table.events(for: .validMock)
            #expect(events3 == .write)
            read.resume(with: .success(()))

            let remaining = table.take([], for: .validMock)
            let events4 = remaining.events
            #expect(events4 == .write)
            let isEmpty = table.isEmpty
            #expect(isEmpty)
            remaining.resume(with: .success(()))
        }
    }

    @Test
    func take_ReturnsWaiterForBothEvents_ForEither() async throws {
        try await withWaiters { first, _, second, _ in
            var table = SlotTable()
            for (continuation, event) in [(first, Socket.Events.read), (second, .write)] {
                table.add(Waiter(continuation, id: .init(), events: [.read, .write]), for: .validMock)
                let slot = table.take([event], for: .validMock)
                let events = slot.events
                #expect(events == [.read, .write])
                let isEmpty = table.isEmpty
                #expect(isEmpty)
                slot.resume(with: .success(()))
            }
        }
    }

    @Test
    func takeID_ReturnsOnlyThatWaiter() async throws {
        try await withWaiters { reader, readerID, writer, writerID in
            var table = SlotTable()
            table.add(Waiter(reader, id: readerID, events: .read), for: .validMock)
            table.add(Waiter(writer, id: writerID, events: .write), for: .validMock)

            let unknown = table.take(Waiter.ID(), for: .validMock)
            let events = unknown.events
            #expect(events == [])
            unknown.resume(with: .success(()))

            let write = table.take(writerID, for: .validMock)
            let events2 = write.events
            #expect(events2 == .write)
            write.resume(with: .success(()))

            let removed = table.remove(.validMock)
            let events3 = removed.events
            #expect(events3 == .read)
            removed.resume(with: .success(()))
        }
    }

    @Test
    func markRemoved_TakesWaiters_AndMarksSocketUntilRemoved() async throws {
        try await withWaiters { reader, _, writer, _ in
            var table = SlotTable()
            table.add(Waiter(reader, id: .init(), events: .read), for: .validMock)
            table.add(Waiter(writer, id: .init(), events: .write), for: .validMock)

            let taken = table.markRemoved(.validMock)
            let events = taken.events
            #expect(events == [.read, .write])
            taken.resume(with: .success(()))
            let isRemoved = table.isRemoved(.validMock)
            #expect(isRemoved)
            let isEmpty = table.isEmpty
            #expect(isEmpty)

            // a socket nothing is waiting for is marked too
            let none = table.markRemoved(.invalid)
            none.resume(with: .success(()))
            let isOtherRemoved = table.isRemoved(.invalid)
            #expect(isOtherRemoved)

            // closing the socket forgets it, as its descriptor may be reused
            table.remove(.validMock).resume(with: .success(()))
            let isStillRemoved = table.isRemoved(.validMock)
            #expect(!isStillRemoved)
        }
    }

    @Test
    func forgetRemoved_ForgetsEveryMark() {
        var table = SlotTable()
        table.markRemoved(.validMock).resume(with: .success(()))
        table.markRemoved(.invalid).resume(with: .success(()))

        table.forgetRemoved()
        let isRemoved = table.isRemoved(.validMock)
        #expect(!isRemoved)
        let isOtherRemoved = table.isRemoved(.invalid)
        #expect(!isOtherRemoved)
    }

    @Test
    func slot_KeepsEventsOfEachWaiter() async throws {
        try await withWaiters { both, _, writer, _ in
            var slot = Slot()
            slot.add(Waiter(writer, id: .init(), events: .write))
            let readerEvents = slot.readerEvents
            #expect(readerEvents == [])
            let writerEvents = slot.writerEvents
            #expect(writerEvents == .write)
            slot.take([]).resume(with: .success(()))

            // a task waiting for both events is the reader
            slot.add(Waiter(both, id: .init(), events: [.read, .write]))
            let readerEvents2 = slot.readerEvents
            #expect(readerEvents2 == [.read, .write])
            let writerEvents2 = slot.writerEvents
            #expect(writerEvents2 == [])
            slot.resume(with: .success(()))
        }
    }

    @Test
    func readyList_ResumesEveryWaiterOnce() async throws {
        try await withWaiters { reader, readerID, writer, writerID in
            var table = SlotTable()
            table.add(Waiter(reader, id: readerID, events: .read), for: .validMock)
            table.add(Waiter(writer, id: writerID, events: .write), for: .validMock)

            var ready = ReadyList()
            ready.add(table.take([.read, .write], for: .validMock), with: .success(()))
            ready.add(Slot(), with: .success(()))
            ready.resumeAll()
            // nothing is left to resume twice
            ready.resumeAll()
        }
    }

    typealias Continuation = UnsafeContinuation<Void, any Error>

    /// Calls `body` with the continuations of two suspended tasks, which it must resume.
    private func withWaiters(_ body: @Sendable (Continuation, Waiter.ID, Continuation, Waiter.ID) -> Void) async throws {
        let (stream, suspended) = AsyncStream<Continuation>.makeStream()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<2 {
                group.addTask {
                    try await withUnsafeThrowingContinuation { _ = suspended.yield($0) }
                }
            }
            var iterator = stream.makeAsyncIterator()
            let first = await iterator.next()!
            let second = await iterator.next()!
            body(first, .init(), second, .init())
            try await group.waitForAll()
        }
    }
}
