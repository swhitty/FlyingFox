//
//  EventQueueSocketPool.swift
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

import Dispatch
#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
#if !canImport(Darwin)
import Synchronization
#endif

public protocol EventQueue: SendableMetatype {
    mutating func open() throws
    mutating func stop() throws
    mutating func close() throws

    mutating func addEvents(_ events: Socket.Events, for socket: Socket.FileDescriptor) throws
    mutating func removeEvents(_ events: Socket.Events, for socket: Socket.FileDescriptor) throws
    func getNotifications() throws -> [EventNotification]

    /// Whether a notification also removes the events it reports, and perhaps the socket's other
    /// events, so they must be added again to be notified again. Defaults to false.
    var isOneShot: Bool { get }
}

public extension EventQueue {
    var isOneShot: Bool { false }
}

public struct EventNotification: Equatable, Sendable {
    public var file: Socket.FileDescriptor
    public var events: Socket.Events
    public var errors: Set<Error>

    public enum Error: Sendable {
        case endOfFile
        case error
    }

    public init(file: Socket.FileDescriptor, events: Socket.Events, errors: Set<Error>) {
        self.file = file
        self.events = events
        self.errors = errors
    }
}

@available(*, unavailable, message: "use .make(maxEvents:)")
public func makeEventQueuePool(maxEvents limit: Int = 20) -> any AsyncSocketPool {
    fatalError("init pool directly")
}

public extension AsyncSocketPool where Self == SocketPool<Poll> {

    static func make(maxEvents limit: Int = 256, logger: some Logging = .disabled) -> some AsyncSocketPool {
    #if canImport(Darwin)
        return .kQueue(maxEvents: limit, logger: logger)
    #elseif canImport(CSystemLinux)
        return .ePoll(maxEvents: limit, logger: logger)
    #else
        return .poll(interval: .seconds(0.01), logger: logger)
    #endif
    }
}

/// Suspends tasks until their sockets are ready, guarding its state with a lock.
///
/// Tasks are resumed only once the lock is released. Cancelling a task holds its status lock
/// while the handler in `suspendSocket` waits for the pool's lock, and resuming that task needs
/// its status lock.
public final class SocketPool<Queue: EventQueue>: AsyncSocketPool {

    private let shared: Mutex<Shared>
    private let dispatchQueue: DispatchQueue
    private let socketAdded = DispatchSemaphore(value: 0)
    private let logger: any Logging

    // `Queue` need not be Sendable: only the lock's holder uses it, or a copy waiting on its thread
    private struct Shared: ~Copyable, @unchecked Sendable {
        var queue: Queue
        var state: State?
        var slots = SlotTable()
        // the queue's thread is waiting for `socketAdded`
        var isIdle = false
    }

    enum State {
        case ready
        case running
        case complete
    }

    public init(queue: Queue, dispatchQueue: DispatchQueue = .init(label: "flyingfox"), logger: some Logging = .disabled) {
        self.shared = Mutex(Shared(queue: queue))
        self.dispatchQueue = dispatchQueue
        self.logger = logger
    }

    public func prepare() async throws {
        logger.logInfo("SocketPoll prepare")
        try shared.withLock {
            try $0.queue.open()
            $0.state = .ready
            // a socket removed as the pool last stopped may never have been closed through it
            $0.slots.forgetRemoved()
        }
    }

    public func run() async throws {
        try shared.withLock {
            guard $0.state == .ready else { throw Error("Not Ready") }
            $0.state = .running
        }
        defer { cancelAll() }

        do {
            try await withIdentifiableThrowingContinuation { (continuation: IdentifiableContinuation<Void, any Swift.Error>) in
                dispatchQueue.async {
                    do {
                        try self.processNotifications()
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            } onCancel: { _ in
                self.stopQueue()
            }
        } catch where Task.isCancelled {
            // cancelling stops the queue, failing the wait with the queue's own error
            throw CancellationError()
        }
    }

    /// Suspends a socket, returning when the socket is ready for the requested events.
    ///
    /// One task at a time can wait to read from a socket, and one to write to it. Throws when
    /// another task is already waiting for any of the events.
    public func suspendSocket(_ socket: Socket, untilReadyFor events: Socket.Events) async throws {
        let id = Waiter.ID()
        try await withTaskCancellationHandler {
            try await withUnsafeThrowingContinuation {
                addContinuation($0, id: id, for: socket.file, events: events)
            }
        } onCancel: {
            cancelWaiter(id: id, for: socket.file)
        }
    }

    public func removeSocket(_ socket: Socket) async {
        let slot = shared.withLock {
            // a task that is about to wait for the socket must not be left waiting
            let slot = $0.slots.markRemoved(socket.file)
            removeAllEvents(for: socket.file, waiting: slot, from: &$0.queue)
            return slot
        }
        slot.resume(with: .failure(SocketError.disconnected))
    }

    public func closeSocket(_ socket: Socket) async throws {
        let slot = shared.withLock {
            // no longer remembered as removed, as the descriptor may be reused by another socket
            let slot = $0.slots.remove(socket.file)
            removeAllEvents(for: socket.file, waiting: slot, from: &$0.queue)
            return slot
        }
        slot.resume(with: .failure(SocketError.disconnected))
        // Closed once the lock is released: the queue's thread may have just copied the socket
        // to wait on. WSAPoll fails when it starts with no valid socket, ending the pool.
        try socket.close()
    }

    private func addContinuation(
        _ continuation: UnsafeContinuation<Void, any Swift.Error>,
        id: Waiter.ID,
        for socket: Socket.FileDescriptor,
        events: Socket.Events
    ) {
        do {
            try shared.withLock {
                guard $0.state == .ready || $0.state == .running else {
                    throw Error("Not Ready")
                }
                // Cancelling takes this lock to find the waiter, so a task cancelled before now
                // found nothing and must not be left waiting.
                try Task.checkCancellation()
                guard !$0.slots.isRemoved(socket) else {
                    throw SocketError.disconnected
                }
                let others = $0.slots.events(for: socket)
                guard others.isDisjoint(with: events) else {
                    throw Error("Another task is already waiting for the socket")
                }
                // adding events to a one-shot queue replaces the socket's others
                try $0.queue.addEvents($0.queue.isOneShot ? events.union(others) : events, for: socket)
                $0.slots.add(Waiter(continuation, id: id, events: events), for: socket)
                if $0.isIdle {
                    $0.isIdle = false
                    socketAdded.signal()
                }
            }
        } catch {
            continuation.resume(throwing: error)
        }
    }

    private func cancelWaiter(id: Waiter.ID, for socket: Socket.FileDescriptor) {
        let slot = shared.withLock {
            let slot = $0.slots.take(id, for: socket)
            // A one-shot queue is left as it is: its notification finds nobody waiting.
            if !$0.queue.isOneShot {
                removeEvents(of: slot, for: socket, from: &$0.queue)
            }
            return slot
        }
        slot.resume(with: .failure(CancellationError()))
    }

    // Resumes sockets as they become ready, on the queue's own thread, until the queue is
    // stopped or fails.
    private func processNotifications() throws {
        // The copy waits without the lock. A one-shot queue keeps its sockets in the kernel, so
        // one copy sees them all; any other is copied for each wait to see those added since.
        var queue = copyQueue()
        var ready = ReadyList()
        while true {
            let notifications = try queue.value.getNotifications()
            // one lock for the batch, which tasks resumed along the way would contend for
            shared.withLock {
                for notification in notifications {
                    ready.add(takeWaiters(for: notification, from: &$0), with: notification.result)
                }
            }
            ready.resumeAll()
            if !queue.value.isOneShot {
                queue = copyQueue()
            }
        }
    }

    private func takeWaiters(for notification: EventNotification, from shared: inout Shared) -> Slot {
        let file = notification.file
        let slot = shared.slots.take(notification.events, for: file)
        if shared.queue.isOneShot {
            // the notification may have removed the events of a task that is still waiting
            let remaining = shared.slots.events(for: file)
            if !remaining.isEmpty {
                do {
                    try shared.queue.addEvents(remaining, for: file)
                } catch {
                    logger.logError("SocketPool queue.addEvents: \(error)")
                }
            }
        } else {
            removeEvents(of: slot, for: file, from: &shared.queue)
        }
        return slot
    }

    // Copies the queue for its thread to wait on. A queue that is handed its sockets for each
    // wait has nothing to wait for until a task is waiting, and WSAPoll fails without a socket.
    private func copyQueue() -> UncheckedSendable<Queue> {
        while true {
            let queue: UncheckedSendable<Queue>? = shared.withLock {
                $0.isIdle = !$0.queue.isOneShot && $0.state == .running && $0.slots.isEmpty
                return $0.isIdle ? nil : UncheckedSendable($0.queue)
            }
            if let queue {
                return queue
            }
            socketAdded.wait()
        }
    }

    private func stopQueue() {
        shared.withLock {
            try? $0.queue.stop()
            // before the thread next decides whether to wait for a socket
            $0.state = .complete
            if $0.isIdle {
                $0.isIdle = false
                socketAdded.signal()
            }
        }
    }

    private func cancelAll() {
        logger.logInfo("SocketPoll cancelAll")
        var slots = SlotTable()
        shared.withLock {
            try? $0.queue.stop()
            $0.state = .complete
            swap(&$0.slots, &slots)
            // the queue's thread has finished and nothing can be added, so its descriptors are unused
            try? $0.queue.close()
        }
        slots.removeAll(with: .failure(CancellationError()))
    }

    // Removes the events of tasks that have stopped waiting, each as it was added: `Poll`
    // keeps the events of each task apart.
    private func removeEvents(of slot: borrowing Slot, for socket: Socket.FileDescriptor, from queue: inout Queue) {
        removeEvents(slot.readerEvents, for: socket, from: &queue)
        removeEvents(slot.writerEvents, for: socket, from: &queue)
    }

    private func removeEvents(_ events: Socket.Events, for socket: Socket.FileDescriptor, from queue: inout Queue) {
        guard !events.isEmpty else { return }
        do {
            try queue.removeEvents(events, for: socket)
        } catch {
            logger.logError("SocketPool queue.removeEvents: \(error)")
        }
    }

    // Removes every event of a socket that is leaving the pool, with `slot` the tasks that
    // were waiting for it.
    private func removeAllEvents(for socket: Socket.FileDescriptor, waiting slot: borrowing Slot, from queue: inout Queue) {
        if queue.isOneShot {
            // Events outlast a wait that was cancelled or notified. Fails when the socket is
            // already closed, which removed them.
            try? queue.removeEvents([.read, .write], for: socket)
        } else {
            removeEvents(of: slot, for: socket, from: &queue)
        }
    }

    private struct Error: LocalizedError {
        var errorDescription: String?

        init(_ description: String) {
            self.errorDescription = description
        }
    }
}

// For tests
extension SocketPool {

    var queue: Queue {
        shared.withLock { UncheckedSendable($0.queue) }.value
    }

    var state: State? {
        shared.withLock { $0.state }
    }

    func suspendedEvents(for socket: Socket) -> Socket.Events {
        shared.withLock { $0.slots.events(for: socket.file) }
    }

    package func isSuspended(_ socket: Socket) -> Bool {
        !suspendedEvents(for: socket).isEmpty
    }
}

private struct UncheckedSendable<Value>: @unchecked Sendable {
    var value: Value

    init(_ value: Value) {
        self.value = value
    }
}

private extension EventNotification {
    var result: Result<Void, any Swift.Error> {
        errors.isEmpty ? .success(()) : .failure(SocketError.disconnected)
    }
}
