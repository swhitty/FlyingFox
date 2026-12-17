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

/// The events a socket waits for, as bits.
package struct SocketEventMask: OptionSet, Sendable {
    package var rawValue: UInt8

    package static let read = SocketEventMask(rawValue: 1)
    package static let write = SocketEventMask(rawValue: 2)

    package init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    package init(_ events: Socket.Events) {
        var rawValue: UInt8 = 0
        for event in events {
            switch event {
            case .read: rawValue |= 1
            case .write: rawValue |= 2
            }
        }
        self.rawValue = rawValue
    }

    package var events: Socket.Events {
        var events = Socket.Events()
        if contains(.read) { events.insert(.read) }
        if contains(.write) { events.insert(.write) }
        return events
    }
}

/// An event queue whose sockets are armed for one notification at a time, from any thread.
///
/// A pool arms a socket each time a task suspends on it and never has to remove the events
/// afterwards, so a suspension costs one call to the queue rather than two.
package protocol OneShotEventQueue: EventQueue {

    /// Arms `socket` for `events`. The first of them to happen is notified once, after which
    /// the socket stays disarmed until it is armed again. Safe to call from any thread.
    /// - Parameter isRegistered: a hint that the queue has armed this descriptor before.
    func armEvents(_ events: SocketEventMask, for socket: Socket.FileDescriptor, isRegistered: Bool) throws

    /// Removes `socket` from the queue. Safe to call from any thread.
    func disarmEvents(for socket: Socket.FileDescriptor)

    /// Waits for events until the queue is stopped or fails, calling `body` with each: the
    /// socket, the events that happened (none when an error is all there is to report) and
    /// whether the socket failed.
    func waitForEvents(_ body: (Socket.FileDescriptor, SocketEventMask, _ isError: Bool) -> Void) throws
}

public final class SocketPool<Queue: EventQueue>: AsyncSocketPool, Sendable {

    private let dispatchQueue: DispatchQueue
    private let logger: any Logging
    // The queue's lifecycle. Taken after a shard's lock, never before.
    private let lifecycle: Mutex<Lifecycle>
    // Suspended sockets, shared out by descriptor so that sockets suspending and resuming on
    // different threads rarely meet on the same lock. A queue that is not one-shot is
    // mutated on each suspension, so it has a single shard.
    private let shards: [SocketShard]

    private struct Lifecycle: @unchecked Sendable {
        var queue: Queue
        var state: State?
        var loop: Continuation?
    }

    public init(queue: Queue, dispatchQueue: DispatchQueue = .init(label: "flyingfox"), logger: some Logging = .disabled) {
        self.lifecycle = Mutex(Lifecycle(queue: queue))
        self.dispatchQueue = dispatchQueue
        self.logger = logger
        let count = queue is any OneShotEventQueue ? SocketShard.defaultCount : 1
        self.shards = (0..<count).map { _ in SocketShard() }
    }

    var queue: Queue { lifecycle.withLock { UncheckedSendable($0.queue) }.value }
    var state: State? { lifecycle.withLock { $0.state } }

    private func shard(for socket: Socket.FileDescriptor) -> SocketShard {
        shards[Int(UInt32(bitPattern: Int32(socket.rawValue))) % shards.count]
    }

    public func prepare() async throws {
        logger.logInfo("SocketPoll prepare")
        let queue = try lifecycle.withLock {
            try $0.queue.open()
            $0.state = .ready
            return UncheckedSendable($0.queue)
        }.value
        for shard in shards {
            shard.state.withLock {
                $0.isOpen = true
                $0.armer = queue as? any OneShotEventQueue
            }
        }
    }

    public func run() async throws {
        let queue = try lifecycle.withLock {
            guard $0.state == .ready else { throw Error("Not Ready") }
            $0.state = .running
            return UncheckedSendable($0.queue)
        }.value
        defer { cancelAll() }

        if let queue = queue as? any OneShotEventQueue {
            try await runEventLoop(on: queue)
        } else {
            repeat {
                try await suspendUntilContinuationsExist()
                try await waitForNotifications()
            } while true
        }
    }

    public func suspendSocket(_ socket: Socket, untilReadyFor events: Socket.Events) async throws {
        let file = socket.file
        let events = SocketEventMask(events)
        // a task suspends in one place at a time, so the task identifies its suspension
        let id = SocketWaiting.ID()
        try await withTaskCancellationHandler {
            try await withUnsafeThrowingContinuation { continuation in
                appendContinuation(continuation, id: id, for: file, events: events)
            }
        } onCancel: {
            cancelContinuation(id: id, for: file)
        }
    }

    public func removeSocket(_ socket: Socket) async {
        let file = socket.file
        let continuations = shard(for: file).state.withLock { state in
            let (continuations, events, isRegistered) = state.waiting.removeSocket(file)
            if let armer = state.armer {
                if isRegistered {
                    armer.disarmEvents(for: file)
                }
            } else if !events.isEmpty {
                removeEvents(events, for: file)
            }
            return continuations
        }
        for continuation in continuations {
            continuation.resume(throwing: SocketError.disconnected)
        }
    }

    func isSuspended(_ socket: Socket) -> Bool {
        shard(for: socket.file).state.withLock { $0.waiting.isWaiting(for: socket.file) }
    }

    // Waits on the queue's own thread, resuming sockets from there as they become ready,
    // until the queue is stopped or fails.
    private func runEventLoop(on queue: any OneShotEventQueue) async throws {
        nonisolated(unsafe) let queue = queue
        let shards = shards
        do {
            try await withIdentifiableThrowingContinuation { (continuation: Continuation) in
                dispatchQueue.async {
                    do {
                        var resumed = [SocketWaiting.Continuation]()
                        try queue.waitForEvents { file, events, isError in
                            SocketShard.resume(file, events: events, isError: isError, in: shards, scratch: &resumed)
                        }
                        continuation.resume(throwing: SocketError.disconnected)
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

    // Waits once on a copy of the queue, resuming sockets from the queue's thread.
    private func waitForNotifications() async throws {
        try Task.checkCancellation()
        nonisolated(unsafe) let queue = queue
        do {
            try await withIdentifiableThrowingContinuation { (continuation: Continuation) in
                dispatchQueue.async {
                    do {
                        self.processNotifications(try queue.getNotifications())
                        continuation.resume()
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

    private func stopQueue() {
        lifecycle.withLock { try? $0.queue.stop() }
    }

    // Resumes the sockets of a queue that is not one-shot.
    private func processNotifications(_ notifications: [EventNotification]) {
        var resumed = [SocketWaiting.Continuation]()
        for notification in notifications {
            let file = notification.file
            let count = resumed.count
            shards[0].state.withLock { state in
                let (_, released) = state.waiting.removeContinuations(for: file, events: SocketEventMask(notification.events), into: &resumed)
                if !released.isEmpty {
                    removeEvents(released, for: file)
                }
            }
            for continuation in resumed[count...] {
                continuation.resume(with: notification.result)
            }
        }
    }

    enum State {
        case ready
        case running
        case complete
    }

    private func cancelAll() {
        logger.logInfo("SocketPoll cancelAll")
        lifecycle.withLock {
            try? $0.queue.stop()
            $0.state = .complete
        }
        // Once every shard is closed no suspension can arm the queue, so nothing can be
        // using its descriptors when they are closed.
        var continuations = [SocketWaiting.Continuation]()
        for shard in shards {
            shard.state.withLock {
                $0.isOpen = false
                $0.armer = nil
                continuations.append(contentsOf: $0.waiting.removeAll())
            }
        }
        let loop = lifecycle.withLock {
            let loop = $0.loop
            $0.loop = nil
            try? $0.queue.close()
            return loop
        }
        for continuation in continuations {
            continuation.resume(throwing: CancellationError())
        }
        loop?.resume(throwing: CancellationError())
    }

    typealias Continuation = IdentifiableContinuation<Void, any Swift.Error>

    // Suspends the loop of a queue that is not one-shot while no socket is waiting.
    private func suspendUntilContinuationsExist() async throws {
        try await withIdentifiableThrowingContinuation { (continuation: Continuation) in
            let isWaiting = shards[0].state.withLock { state in
                guard state.waiting.isEmpty else { return true }
                lifecycle.withLock { $0.loop = continuation }
                return false
            }
            if isWaiting {
                continuation.resume()
            }
        } onCancel: { id in
            let loop = self.lifecycle.withLock { lifecycle -> Continuation? in
                guard let loop = lifecycle.loop, loop.id == id else { return nil }
                lifecycle.loop = nil
                return loop
            }
            loop?.resume(throwing: CancellationError())
        }
    }

    private func appendContinuation(
        _ continuation: SocketWaiting.Continuation,
        id: SocketWaiting.ID,
        for socket: Socket.FileDescriptor,
        events: SocketEventMask
    ) {
        var loop: Continuation?
        let failure = shard(for: socket).state.withLock { state -> (any Swift.Error)? in
            guard state.isOpen else {
                return Error("Not Ready")
            }
            // Cancelling takes this lock to remove the continuation, so a task cancelled
            // before now finds nothing to remove and must not be left waiting.
            guard !id.isCancelled else {
                return CancellationError()
            }
            let (events, isRegistered) = state.waiting.appendContinuation(continuation, id: id, for: socket, events: events)
            do {
                if let armer = state.armer {
                    try armer.armEvents(events, for: socket, isRegistered: isRegistered)
                    if !isRegistered {
                        state.waiting.setRegistered(socket)
                    }
                } else {
                    loop = try lifecycle.withLock {
                        try $0.queue.addEvents(events.events, for: socket)
                        let loop = $0.loop
                        $0.loop = nil
                        return loop
                    }
                }
                return nil
            } catch {
                if let (_, released) = state.waiting.removeContinuation(id: id, for: socket),
                   state.armer == nil, !released.isEmpty {
                    removeEvents(released, for: socket)
                }
                return error
            }
        }
        loop?.resume()
        if let failure {
            continuation.resume(throwing: failure)
        }
    }

    private func cancelContinuation(id: SocketWaiting.ID, for socket: Socket.FileDescriptor) {
        let continuation = shard(for: socket).state.withLock { state -> SocketWaiting.Continuation? in
            guard let (continuation, released) = state.waiting.removeContinuation(id: id, for: socket) else {
                return nil
            }
            // A one-shot queue is left armed: its notification finds nobody waiting, and
            // the socket is armed again by its next suspension.
            if state.armer == nil, !released.isEmpty {
                removeEvents(released, for: socket)
            }
            return continuation
        }
        continuation?.resume(throwing: CancellationError())
    }

    // Removes events from a queue that is not one-shot. Called holding the shard's lock.
    private func removeEvents(_ events: SocketEventMask, for socket: Socket.FileDescriptor) {
        do {
            try lifecycle.withLock { try $0.queue.removeEvents(events.events, for: socket) }
        } catch {
            logger.logError("resumeContinuation queue.removeEvents: \(error)")
        }
    }

    private struct Error: LocalizedError {
        var errorDescription: String?

        init(_ description: String) {
            self.errorDescription = description
        }
    }

    typealias Waiting = SocketWaiting
}

// Sockets suspended in a pool, by descriptor. Kept out of the generic `SocketPool` so the code
// that suspends and resumes sockets is compiled once, for concrete types.
struct SocketWaiting {
    typealias Continuation = UnsafeContinuation<Void, any Swift.Error>

    /// The task that is suspended.
    struct ID: Equatable, @unchecked Sendable {
        private let task: UnsafeCurrentTask?

        /// The current task.
        init() {
            self.task = withUnsafeCurrentTask { $0 }
        }

        var isCancelled: Bool { task?.isCancelled ?? false }
    }

    private var storage: [Socket.FileDescriptor: Entry] = [:]
    private var count = 0

    private struct Entry {
        var waiters: [(continuation: Continuation, id: ID, events: SocketEventMask)] = []
        // a one-shot queue has armed the descriptor before
        var isRegistered = false

        var events: SocketEventMask {
            waiters.reduce(into: SocketEventMask()) { $0.formUnion($1.events) }
        }
    }

    var isEmpty: Bool { count == 0 }

    func isWaiting(for socket: Socket.FileDescriptor) -> Bool {
        storage[socket]?.waiters.isEmpty == false
    }

    // Adds continuation returning all events required by all waiters
    @discardableResult
    mutating func appendContinuation(_ continuation: Continuation,
                                     id: ID,
                                     for socket: Socket.FileDescriptor,
                                     events: SocketEventMask) -> (events: SocketEventMask, isRegistered: Bool) {
        count += 1
        return Self.append((continuation, id, events), to: &storage[socket, default: Entry()])
    }

    private static func append(_ waiter: (continuation: Continuation, id: ID, events: SocketEventMask),
                               to entry: inout Entry) -> (events: SocketEventMask, isRegistered: Bool) {
        entry.waiters.append(waiter)
        return (entry.events, entry.isRegistered)
    }

    mutating func setRegistered(_ socket: Socket.FileDescriptor) {
        storage[socket]?.isRegistered = true
    }

    // Removes a continuation, returning it with any events that are no longer being waited
    mutating func removeContinuation(id: ID,
                                     for socket: Socket.FileDescriptor) -> (continuation: Continuation, released: SocketEventMask)? {
        guard let index = storage.index(forKey: socket) else { return nil }
        guard let removed = Self.remove(id: id, from: &storage.values[index]) else { return nil }
        count -= 1
        dropEntryIfUnused(at: index)
        return removed
    }

    private static func remove(id: ID, from entry: inout Entry) -> (continuation: Continuation, released: SocketEventMask)? {
        guard let idx = entry.waiters.firstIndex(where: { $0.id == id }) else { return nil }
        let waiter = entry.waiters.remove(at: idx)
        return (waiter.continuation, waiter.events.subtracting(entry.events))
    }

    // Removes the continuations waiting for any of the events, or every continuation when
    // there are no events, appending them to `resumed`. Returns the events still waited
    // for, and those no longer waited for.
    mutating func removeContinuations(for socket: Socket.FileDescriptor,
                                      events: SocketEventMask,
                                      into resumed: inout [Continuation]) -> (remaining: SocketEventMask, released: SocketEventMask) {
        guard let index = storage.index(forKey: socket) else { return ([], []) }
        let before = resumed.count
        let result = Self.remove(events: events, from: &storage.values[index], into: &resumed)
        count -= resumed.count - before
        dropEntryIfUnused(at: index)
        return result
    }

    private static func remove(events: SocketEventMask,
                               from entry: inout Entry,
                               into resumed: inout [Continuation]) -> (remaining: SocketEventMask, released: SocketEventMask) {
        var released = SocketEventMask()
        var remaining = SocketEventMask()
        var kept = 0
        for idx in entry.waiters.indices {
            let waiter = entry.waiters[idx]
            if events.isEmpty || !events.isDisjoint(with: waiter.events) {
                resumed.append(waiter.continuation)
                released.formUnion(waiter.events)
            } else {
                remaining.formUnion(waiter.events)
                entry.waiters[kept] = waiter
                kept += 1
            }
        }
        entry.waiters.removeSubrange(kept...)
        return (remaining, released.subtracting(remaining))
    }

    // Forgets the socket, returning its continuations and the events they waited for.
    mutating func removeSocket(_ socket: Socket.FileDescriptor) -> (continuations: [Continuation], events: SocketEventMask, isRegistered: Bool) {
        guard let entry = storage.removeValue(forKey: socket) else { return ([], [], false) }
        count -= entry.waiters.count
        return (entry.waiters.map(\.continuation), entry.events, entry.isRegistered)
    }

    mutating func removeAll() -> [Continuation] {
        let continuations = storage.values.flatMap { $0.waiters.map(\.continuation) }
        storage = [:]
        count = 0
        return continuations
    }

    func events(for socket: Socket.FileDescriptor) -> SocketEventMask {
        storage[socket]?.events ?? []
    }

    // An entry that has not been armed by a one-shot queue is dropped with its last waiter.
    private mutating func dropEntryIfUnused(at index: Dictionary<Socket.FileDescriptor, Entry>.Index) {
        if storage.values[index].waiters.isEmpty, !storage.values[index].isRegistered {
            storage.remove(at: index)
        }
    }
}

final class SocketShard: Sendable {
    let state = Mutex(State())

    static var defaultCount: Int { 1024 }

    struct State: @unchecked Sendable {
        var isOpen = false
        var armer: (any OneShotEventQueue)?
        var waiting = SocketWaiting()
    }

    // Resumes the sockets waiting for an event from a one-shot queue.
    static func resume(_ file: Socket.FileDescriptor,
                       events: SocketEventMask,
                       isError: Bool,
                       in shards: [SocketShard],
                       scratch resumed: inout [SocketWaiting.Continuation]) {
        resumed.removeAll(keepingCapacity: true)
        let shard = shards[Int(UInt32(bitPattern: Int32(file.rawValue))) % shards.count]
        shard.state.withLock { state in
            let (remaining, _) = state.waiting.removeContinuations(for: file, events: events, into: &resumed)
            // the notification disarmed the socket
            if !remaining.isEmpty {
                try? state.armer?.armEvents(remaining, for: file, isRegistered: true)
            }
        }
        if isError {
            for continuation in resumed {
                continuation.resume(throwing: SocketError.disconnected)
            }
        } else {
            for continuation in resumed {
                continuation.resume()
            }
        }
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
