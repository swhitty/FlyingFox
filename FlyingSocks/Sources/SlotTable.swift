//
//  SlotTable.swift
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

/// A task suspended waiting for a socket.
///
/// Resuming it consumes it, so it can't be resumed twice, and dropping it without resuming it
/// traps. Replace its continuation with the standard library's `Continuation`, which does the
/// same, once the minimum supported Swift version includes it.
struct Waiter: ~Copyable, Sendable {
    let id: ID
    let events: Socket.Events
    fileprivate var continuation: UnsafeContinuation<Void, any Error>?

    /// Identifies one wait. A closed socket's descriptor can be reused while the task that waited
    /// for it is still being cancelled, which must not cancel a task waiting for the new socket.
    final class ID: Sendable { }

    init(_ continuation: UnsafeContinuation<Void, any Error>, id: ID, events: Socket.Events) {
        self.id = id
        self.events = events
        self.continuation = continuation
    }

    consuming func resume(with result: Result<Void, any Error>) {
        continuation.take()?.resume(with: result)
    }

    deinit {
        precondition(continuation == nil, "Waiter dropped without being resumed")
    }
}

/// The tasks waiting for a socket: at most one to read and one to write.
struct Slot: ~Copyable, Sendable {
    // a task waiting for both events is kept in `read`
    fileprivate var read: Waiter?
    fileprivate var write: Waiter?

    init() { }

    var events: Socket.Events {
        read.events.union(write.events)
    }

    /// The events of the task kept to read, which may include writing.
    var readerEvents: Socket.Events { read.events }

    /// The events of the task kept to write.
    var writerEvents: Socket.Events { write.events }

    mutating func add(_ waiter: consuming Waiter) {
        precondition(events.isDisjoint(with: waiter.events))
        if waiter.events.contains(.read) {
            read = consume waiter
        } else {
            write = consume waiter
        }
    }

    /// Takes the tasks waiting for any of `events`, or every task when `events` is empty.
    mutating func take(_ events: Socket.Events) -> Slot {
        var taken = Slot()
        if events.isEmpty || !read.events.isDisjoint(with: events) {
            taken.read = read.take()
        }
        if events.isEmpty || !write.events.isDisjoint(with: events) {
            taken.write = write.take()
        }
        return taken
    }

    mutating func take(_ id: Waiter.ID) -> Slot {
        var taken = Slot()
        if read.id === id {
            taken.read = read.take()
        } else if write.id === id {
            taken.write = write.take()
        }
        return taken
    }

    consuming func resume(with result: Result<Void, any Error>) {
        read.take()?.resume(with: result)
        write.take()?.resume(with: result)
    }
}

private extension Optional where Wrapped == Waiter {

    var id: Waiter.ID? {
        switch self {
        case .some(let waiter): waiter.id
        case .none: nil
        }
    }

    var events: Socket.Events {
        switch self {
        case .some(let waiter): waiter.events
        case .none: []
        }
    }
}

/// Tasks taken from their slots while holding the pool's lock, to resume once it is released.
///
/// Replace the array with a `UniqueArray` of waiters once the minimum supported Swift version
/// includes it.
struct ReadyList: ~Copyable {
    private var tasks = [(continuation: UnsafeContinuation<Void, any Error>, result: Result<Void, any Error>)]()

    mutating func add(_ slot: consuming Slot, with result: Result<Void, any Error>) {
        if let continuation = slot.read?.continuation.take() {
            tasks.append((continuation, result))
        }
        if let continuation = slot.write?.continuation.take() {
            tasks.append((continuation, result))
        }
    }

    mutating func resumeAll() {
        for task in tasks {
            task.continuation.resume(with: task.result)
        }
        tasks.removeAll(keepingCapacity: true)
    }

    deinit {
        precondition(tasks.isEmpty, "ReadyList dropped without resuming its tasks")
    }
}

/// A slot for each socket that has been waited for.
///
/// Replace the dictionary with a `UniqueArray` indexed by descriptor, at least off Windows, once
/// the minimum supported Swift version includes it.
struct SlotTable: ~Copyable {

    private var entries = [Socket.FileDescriptor: Entry]()

    // `Dictionary` can't hold a noncopyable value
    private final class Entry {
        var slot = Slot()
        // removed from the pool, so nothing more can wait for the socket
        var isRemoved = false
    }

    var isEmpty: Bool {
        entries.values.allSatisfy { $0.slot.events.isEmpty }
    }

    func events(for socket: Socket.FileDescriptor) -> Socket.Events {
        entries[socket]?.slot.events ?? []
    }

    func isRemoved(_ socket: Socket.FileDescriptor) -> Bool {
        entries[socket]?.isRemoved ?? false
    }

    mutating func add(_ waiter: consuming Waiter, for socket: Socket.FileDescriptor) {
        if let entry = entries[socket] {
            entry.slot.add(waiter)
        } else {
            let entry = Entry()
            entry.slot.add(waiter)
            entries[socket] = entry
        }
    }

    /// Takes the tasks waiting for any of `events`, or every task when `events` is empty.
    mutating func take(_ events: Socket.Events, for socket: Socket.FileDescriptor) -> Slot {
        entries[socket]?.slot.take(events) ?? Slot()
    }

    mutating func take(_ id: Waiter.ID, for socket: Socket.FileDescriptor) -> Slot {
        entries[socket]?.slot.take(id) ?? Slot()
    }

    /// Takes every task waiting for the socket, and marks it removed until it is closed. A
    /// socket that nothing is waiting for is marked too: its task may be about to wait.
    mutating func markRemoved(_ socket: Socket.FileDescriptor) -> Slot {
        if let entry = entries[socket] {
            entry.isRemoved = true
            return entry.slot.take([])
        } else {
            let entry = Entry()
            entry.isRemoved = true
            entries[socket] = entry
            return Slot()
        }
    }

    /// Forgets which sockets were removed. Nothing is waiting for a removed socket.
    mutating func forgetRemoved() {
        entries = entries.filter { !$0.value.isRemoved }
    }

    /// Takes every task waiting for the socket and forgets it, as its descriptor is closed and
    /// may be reused by another socket.
    mutating func remove(_ socket: Socket.FileDescriptor) -> Slot {
        entries.removeValue(forKey: socket)?.slot.take([]) ?? Slot()
    }

    mutating func removeAll(with result: Result<Void, any Error>) {
        for entry in entries.values {
            entry.slot.take([]).resume(with: result)
        }
        entries = [:]
    }
}
