//
//  SocketPool+kQueueTests.swift
//  FlyingFox
//
//  Created by Simon Whitty on 10/09/2022.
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

#if canImport(Darwin)
@testable import FlyingSocks
import Foundation
import Testing

struct kQueueTests {

    @Test
    func queueCloses() throws {
        var queue = try kQueue.make()
        #expect(throws: Never.self) {
            try queue.stop()
        }
    }

    @Test
    func stop_WakesWaitingNotifications() async throws {
        var queue = try kQueue.make()
        defer { try? queue.close() }
        let (s1, s2) = try Socket.makeNonBlockingPair()
        defer {
            try? s1.close()
            try? s2.close()
        }
        try queue.addEvents([.read], for: s1.file)

        // stop a copy sharing the descriptor once the wait below is under way;
        // the copy shares the queue's region, so it can't be sent as Disconnected
        nonisolated(unsafe) let stopping = queue
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) {
            var queue = stopping
            try? queue.stop()
        }

        await #expect(throws: SocketError.disconnected) {
            try await queue.getEvents()
        }
    }

    @Test
    func stop_WakesNotificationsStartedAfterwards() throws {
        var queue = try kQueue.make()
        defer { try? queue.close() }
        // a copy taken before stop, like a wait queued but not yet started
        let pending = queue
        try queue.stop()

        #expect(throws: SocketError.disconnected) {
            try pending.getNotifications()
        }
        #expect(throws: SocketError.disconnected) {
            try pending.getNotifications()
        }
    }

    @Test
    func stop_LeavesDescriptorOpen_UntilClosed() throws {
        var queue = try kQueue.make()
        let file = queue.file
        try queue.stop()
        #expect(fcntl(file.rawValue, F_GETFD) != -1)

        // the closed descriptor can be reused at once by a test running in parallel,
        // so only the queue's own state is checked
        try queue.close()
        #expect(queue.file == .invalid)
    }

    @Test
    func queueThrowsError_Closes() throws {
        #expect(throws: SocketError.self) {
            try kQueue.closeQueue(file: .validMock)
        }
    }

    @Test
    func queueThrowsError_Make() throws {
        #expect(throws: SocketError.self) {
            try kQueue.makeQueue(file: -1)
        }
    }

    @Test
    func addingEventToInvalidDescriptor_ThrowsError() throws {
        var queue = try kQueue.make()

        #expect(throws: SocketError.self) {
            try queue.addEvents(.read, for: .validMock)
        }
    }

    @Test
    func addingAndRemovingEvents() throws {
        var queue = try kQueue.make()
        let (s1, _) = try Socket.makeNonBlockingPair()

        #expect(throws: Never.self) {
            try queue.addEvents(.connection, for: s1.file)
        }
        #expect(queue.existing[s1.file] == .connection)

        #expect(throws: Never.self) {
            try queue.removeEvents(.connection, for: s1.file)
        }
        #expect(queue.existing[s1.file] == nil)
    }

    @Test
    func removingEventFromClosedSocket_ThrowsError_AndForgetsEvent() throws {
        var queue = try kQueue.make()
        let (s1, _) = try Socket.makeNonBlockingPair()
        try queue.addEvents(.read, for: s1.file)
        try s1.close()

        #expect(throws: SocketError.self) {
            try queue.removeEvents(.read, for: s1.file)
        }
        #expect(queue.existing[s1.file] == nil)
    }

    @Test
    func removingOneEvent_KeepsTheOther() throws {
        var queue = try kQueue.make()
        let (s1, _) = try Socket.makeNonBlockingPair()

        try queue.addEvents([.read, .write], for: s1.file)
        #expect(queue.existing[s1.file] == [.read, .write])

        try queue.removeEvents(.write, for: s1.file)
        #expect(queue.existing[s1.file] == .read)

        try queue.removeEvents([.read, .write], for: s1.file)
        #expect(queue.existing[s1.file] == nil)
    }

    @Test
    func filterEvents() {
        #expect(
            Socket.Events.make(from: Int16(EVFILT_READ)) == .read
        )
        #expect(
            Socket.Events.make(from: Int16(EVFILT_WRITE)) == .write
        )
        #expect(
            Socket.Events.make(from: 10100) == nil
        )
    }

    @Test
    func readResult_CreatesNotification() {
        #expect(
            EventNotification.make(from: .make(
                ident: 10,
                filter: EVFILT_READ
            )) == EventNotification(
                file: .init(rawValue: 10),
                events: .read,
                errors: []
            )
        )
    }

    @Test
    func readErrors_CreatesNotification() {
        #expect(
            EventNotification.make(from: .make(
                ident: 10,
                filter: EVFILT_READ,
                flags: EV_ERROR
            )) == EventNotification(
                file: .init(rawValue: 10),
                events: .read,
                errors: [.error]
            )
        )
    }

    @Test
    func errorsIgnored_WhenReadWithDataAvailable() {
        #expect(
            EventNotification.make(from: .make(
                ident: 10,
                filter: EVFILT_READ,
                flags: EV_ERROR,
                data: 5
            )) == EventNotification(
                file: .init(rawValue: 10),
                events: .read,
                errors: []
            )
        )
    }

    @Test
    func writeResult_CreatesNotification() {
        #expect(
            EventNotification.make(from: .make(
                ident: 10,
                filter: EVFILT_WRITE
            )) == EventNotification(
                file: .init(rawValue: 10),
                events: .write,
                errors: []
            )
        )
    }

    @Test
    func writeErrors_CreatesNotification() {
        #expect(
            EventNotification.make(from: .make(
                ident: 10,
                filter: EVFILT_WRITE,
                flags: EV_EOF,
                data: 10
            )) == EventNotification(
                file: .init(rawValue: 10),
                events: .write,
                errors: [.endOfFile]
            )
        )
    }

    @Test
    func invalidFilter_DoesNotCreateNotification() {
        #expect(
            EventNotification.make(from: .make(
                filter: 0
            )) == nil
        )
    }

    @Test
    func queueReturnsEvents() async throws {
        var queue = try kQueue.make()

        let (s1, s2) = try Socket.makeNonBlockingPair()

        try queue.addEvents([.read], for: s2.file)

        let data = Data([10, 20])
        _ = try s1.write(data, from: data.startIndex)

        #expect(
            try await queue.getEvents() == [.init(file: s2.file, events: [.read], errors: [])]
        )
    }

    @Test
    func queueReturnsReadAndWriteEvents() async throws {
        var queue = try kQueue.make()

        let (s1, s2) = try Socket.makeNonBlockingPair()

        let data = Data([10, 20])
        _ = try s1.write(data, from: data.startIndex)

        try queue.addEvents([.read, .write], for: s2.file)

        // one notification per filter
        let notifications = try await queue.getEvents()
        #expect(notifications.allSatisfy { $0.file == s2.file })
        #expect(
            notifications.reduce(Socket.Events()) { $0.union($1.events) } == [.read, .write]
        )
    }

    @Test
    func oneShotQueue_NotifiesOnce_UntilEventsAreAddedAgain() async throws {
        var queue = kQueue(maxEvents: 20, isOneShot: true)
        try queue.open()
        defer { try? queue.close() }
        #expect(queue.isOneShot)
        #expect(!kQueue(maxEvents: 20).isOneShot)

        let (s1, s2) = try Socket.makeNonBlockingPair()
        let (other1, other2) = try Socket.makeNonBlockingPair()
        defer {
            for socket in [s1, s2, other1, other2] { try? socket.close() }
        }
        _ = try s1.write(Data([10]))

        try queue.addEvents(.read, for: s2.file)
        #expect(
            try await queue.getEvents() == [.init(file: s2.file, events: .read, errors: [])]
        )

        // still readable, but not notified again
        try queue.addEvents(.read, for: other2.file)
        _ = try other1.write(Data([20]))
        #expect(
            try await queue.getEvents() == [.init(file: other2.file, events: .read, errors: [])]
        )

        try queue.addEvents(.read, for: s2.file)
        #expect(
            try await queue.getEvents() == [.init(file: s2.file, events: .read, errors: [])]
        )
    }

    @Test
    func queueThrowsErrorIfClosed() async throws {
        var queue = try kQueue.make()
        let (s1, _) = try Socket.makeNonBlockingPair()
        try queue.addEvents([.read], for: s1.file)

        try queue.stop()
        await #expect(throws: SocketError.self) {
            try await queue.getEvents()
        }
    }
}

private extension kQueue {

    static func make() throws -> Self {
        var queue = kQueue(maxEvents: 20)
        try queue.open()
        return queue
    }

    func getEvents() async throws -> [EventNotification] {
        nonisolated(unsafe) let queue = self
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                let result = Result {
                    try queue.getNotifications()
                }
                continuation.resume(with: result)
            }
        }
    }
}

private extension kevent {
    static func make(ident: UInt = 0,
                     filter: Int32 = EVFILT_READ,
                     flags: Int32 = 0,
                     data: Int = 0) -> Self {
        .init(ident: ident,
              filter: Int16(filter),
              flags: UInt16(flags),
              fflags: 0,
              data: data,
              udata: nil)
    }
}
#endif
