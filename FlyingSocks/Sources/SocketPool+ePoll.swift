//
//  SocketPool+ePoll.swift
//  FlyingFox
//
//  Created by Simon Whitty on 30/08/2022.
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

#if canImport(CSystemLinux)
import CSystemLinux
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Android)
import Android
#endif

public extension AsyncSocketPool where Self == SocketPool<ePoll> {
    static func ePoll(triggering: ePoll.TriggerMode = .edge, maxEvents limit: Int = 256, logger: some Logging = .disabled) -> SocketPool<ePoll> {
        .init(triggering: triggering, maxEvents: limit, logger: logger)
    }

    private init(triggering: ePoll.TriggerMode, maxEvents limit: Int, logger: some Logging = .disabled) {
        self.init(queue: FlyingSocks.ePoll(triggering: triggering, maxEvents: limit, logger: logger), logger: logger)
    }
}

public struct ePoll: EventQueue {

    public enum TriggerMode: Sendable {
        case edge
        case level
    }

    private(set) var file: Socket.FileDescriptor
    private(set) var canary: Socket.FileDescriptor
    private(set) var isStopped: Bool
    private(set) var existing: [Socket.FileDescriptor: Socket.Events]
    private let eventsLimit: Int
    private let triggerMode: TriggerMode
    private let logger: any Logging

    public init(triggering: TriggerMode = .edge, maxEvents limit: Int, logger: some Logging = .disabled) {
        self.file = .invalid
        self.canary = .invalid
        self.isStopped = false
        self.existing = [:]
        self.eventsLimit = limit
        self.triggerMode = triggering
        self.logger = logger
    }

    public mutating func open() throws {
        existing = [:]
        isStopped = false
        let file = try Self.makeQueue()
        var canary = Socket.FileDescriptor.invalid
        do {
            canary = try Self.makeEventTrigger()
            var event = CSystemLinux.epoll_event()
            let options: EPOLLEvents = [EPOLLEvents.edgeTriggered, EPOLLEvents.read]
            event.events = options.rawValue
            event.data.fd = canary.rawValue
            guard epoll_ctl(file.rawValue, EPOLL_CTL_ADD, canary.rawValue, &event) != -1 else {
                throw SocketError.makeFailed("epoll_ctl EPOLL_CTL_ADD")
            }
        } catch {
            try? Self.closeEventTrigger(file: canary)
            try? Self.closeQueue(file: file)
            throw error
        }
        self.file = file
        self.canary = canary
    }

    /// Wakes any `getNotifications()` waiting on the queue without closing it.
    ///
    /// The canary is left open until `close()`. Closing it here instead would race a wait
    /// that is about to start: its descriptor could be reused before `epoll_wait` is called.
    public mutating func stop() throws {
        existing = [:]
        guard canary != .invalid, !isStopped else {
            throw SocketError.disconnected
        }
        isStopped = true
        eventfd_write(canary.rawValue, 1)
    }

    /// Closes the queue and its canary. Call only once no `getNotifications()` can still be waiting on it.
    public mutating func close() throws {
        guard file != .invalid else {
            throw SocketError.disconnected
        }
        defer {
            try? Self.closeEventTrigger(file: canary)
            canary = .invalid
            file = .invalid
        }
        try Self.closeQueue(file: file)
    }

    public mutating func addEvents(_ events: Socket.Events, for socket: Socket.FileDescriptor) throws {
        var socketEvents = existing[socket] ?? []
        socketEvents.formUnion(events)
        // Tell the kernel even when the events are recorded as registered: a descriptor
        // closed while registered has left the epoll set, and a socket since given the
        // descriptor would otherwise never be registered.
        try setEvents(socketEvents, for: socket, evenIfRecorded: true)
    }

    public mutating func removeEvents(_ events: Socket.Events, for socket: Socket.FileDescriptor) throws {
        var socketEvents = existing[socket] ?? []
        for evt in events {
            socketEvents.remove(evt)
        }
        try setEvents(socketEvents, for: socket)
    }

    mutating func setEvents(
        _ events: Socket.Events,
        for socket: Socket.FileDescriptor,
        evenIfRecorded: Bool = false
    ) throws {
        guard evenIfRecorded || existing[socket] != events else { return }
        var event = CSystemLinux.epoll_event()
        event.events = events.epollEvents(triggerMode: triggerMode).rawValue
        event.data.fd = socket.rawValue

        let recorded = existing[socket] != nil
        // Record the change before making it. If it fails because the descriptor was closed
        // while registered, the epoll set has dropped it already.
        existing[socket] = events.isEmpty ? nil : events

        if events.isEmpty {
            guard recorded else { return }
            guard epoll_ctl(file.rawValue, EPOLL_CTL_DEL, socket.rawValue, &event) != -1 else {
                throw SocketError.makeFailed("epoll_ctl EPOLL_CTL_DEL")
            }
        } else if epoll_ctl(file.rawValue, recorded ? EPOLL_CTL_MOD : EPOLL_CTL_ADD, socket.rawValue, &event) == -1 {
            // The epoll set can disagree with the record once a descriptor closed while
            // registered is reused: modifying it then fails with ENOENT, adding with EEXIST.
            var retry: Int32?
            if recorded, errno == ENOENT {
                retry = EPOLL_CTL_ADD
            } else if !recorded, errno == EEXIST {
                retry = EPOLL_CTL_MOD
            }
            guard let retry, epoll_ctl(file.rawValue, retry, socket.rawValue, &event) != -1 else {
                existing[socket] = nil
                throw SocketError.makeFailed(recorded ? "epoll_ctl EPOLL_CTL_MOD" : "epoll_ctl EPOLL_CTL_ADD")
            }
        }
    }

    public func getNotifications() throws -> [EventNotification] {
        guard canary != .invalid, !isStopped else {
            throw SocketError.disconnected
        }
        var events = Array(repeating: epoll_event(), count: eventsLimit)
        let status = CSystemLinux.epoll_wait(file.rawValue, &events, Int32(eventsLimit), -1)
        guard status > 0 else {
            // EINTR (signal) is not a failure: report no events so the caller
            // polls again rather than tearing down the server.
            if status == -1 && errno == EINTR {
                return []
            }
            throw SocketError.makeFailed("epoll wait")
        }

        return try events
            .prefix(Int(status))
            .map(makeNotification)
    }

    func makeNotification(from event: epoll_event) throws -> EventNotification {
        var notification = EventNotification.make(from: event)
        if notification.events.isEmpty, let existing = existing[notification.file] {
            notification.events = existing
        }

        if event.data.fd == self.canary.rawValue {
            throw SocketError.disconnected
        }
        return notification
    }

    static func makeQueue(file: Int32 = CSystemLinux.epoll_create1(0)) throws -> Socket.FileDescriptor {
        let file = Socket.FileDescriptor(rawValue: file)
        guard file != .invalid else {
            throw SocketError.makeFailed("epoll")
        }
        return file
    }

    static func makeEventTrigger(file: Int32 = CSystemLinux.eventfd(0, Int32(EFD_NONBLOCK))) throws -> Socket.FileDescriptor {
        let file = Socket.FileDescriptor(rawValue: file)
        guard file != .invalid else {
            throw SocketError.makeFailed("eventfd")
        }
        return file
    }

    static func closeQueue(file: Socket.FileDescriptor) throws {
        guard file != .invalid else { return }
        guard Socket.close(file.rawValue) >= 0 else {
            throw SocketError.makeFailed("epoll")
        }
    }

    static func closeEventTrigger(file: Socket.FileDescriptor) throws {
        guard file != .invalid else { return }
        guard Socket.close(file.rawValue) >= 0 else {
            throw SocketError.makeFailed("eventfd")
        }
    }
}

extension ePoll: OneShotEventQueue {

    package func armEvents(_ events: SocketEventMask, for socket: Socket.FileDescriptor, isRegistered: Bool) throws {
        var event = CSystemLinux.epoll_event()
        // EPOLLONESHOT disarms the descriptor once an event is reported, until it is modified again
        var options: EPOLLEvents = triggerMode == .edge ? [.oneShot, .edgeTriggered] : [.oneShot]
        if events.contains(.read) { options.insert(.read) }
        if events.contains(.write) { options.insert(.write) }
        event.events = options.rawValue
        event.data.fd = socket.rawValue

        guard epoll_ctl(file.rawValue, isRegistered ? EPOLL_CTL_MOD : EPOLL_CTL_ADD, socket.rawValue, &event) == -1 else {
            return
        }
        // The hint is wrong once a descriptor closed while registered is reused: modifying
        // it then fails with ENOENT, and adding one that is still registered with EEXIST.
        var retry: Int32?
        if isRegistered, errno == ENOENT {
            retry = EPOLL_CTL_ADD
        } else if !isRegistered, errno == EEXIST {
            retry = EPOLL_CTL_MOD
        }
        guard let retry, epoll_ctl(file.rawValue, retry, socket.rawValue, &event) != -1 else {
            throw SocketError.makeFailed(isRegistered ? "epoll_ctl EPOLL_CTL_MOD" : "epoll_ctl EPOLL_CTL_ADD")
        }
    }

    package func disarmEvents(for socket: Socket.FileDescriptor) {
        var event = CSystemLinux.epoll_event()
        _ = epoll_ctl(file.rawValue, EPOLL_CTL_DEL, socket.rawValue, &event)
    }

    package func waitForEvents(_ body: (Socket.FileDescriptor, SocketEventMask, _ isError: Bool) -> Void) throws {
        guard canary != .invalid, !isStopped else {
            throw SocketError.disconnected
        }
        let events = UnsafeMutablePointer<epoll_event>.allocate(capacity: eventsLimit)
        defer { events.deallocate() }
        while true {
            let status = CSystemLinux.epoll_wait(file.rawValue, events, Int32(eventsLimit), -1)
            guard status > 0 else {
                // EINTR (signal) is not a failure
                if status == -1 && errno == EINTR { continue }
                throw SocketError.makeFailed("epoll wait")
            }
            let received = UnsafeMutableBufferPointer(start: events, count: Int(status))
            if received.contains(where: { $0.data.fd == canary.rawValue }) {
                throw SocketError.disconnected
            }
            for event in received {
                let pollEvents = EPOLLEvents(rawValue: event.events)
                var mask = SocketEventMask()
                if pollEvents.contains(.read) { mask.insert(.read) }
                if pollEvents.contains(.write) { mask.insert(.write) }
                let isEndOfFile = !pollEvents.contains(.read) && !pollEvents.isDisjoint(with: [.hup, .rdhup])
                let isError = isEndOfFile || !pollEvents.isDisjoint(with: [.err, .pri])
                body(Socket.FileDescriptor(rawValue: event.data.fd), mask, isError)
            }
        }
    }
}

extension EventNotification {

    static func make(from event: epoll_event) -> Self {
        let pollEvents = EPOLLEvents(rawValue: event.events)

        var events = Socket.Events()
        if pollEvents.contains(.read) {
            events.insert(.read)
        }
        if pollEvents.contains(.write) {
            events.insert(.write)
        }

        var notification = EventNotification(
            file: .init(rawValue: event.data.fd),
            events: events,
            errors: []
        )

        if !pollEvents.contains(.read) {
            if pollEvents.contains(.hup) || pollEvents.contains(.rdhup) {
                notification.errors.insert(.endOfFile)
            }
        }

        if pollEvents.contains(.err) || pollEvents.contains(.pri) {
            notification.errors.insert(.error)
        }

        return notification
    }
}

private struct EPOLLEvents: OptionSet, Hashable {
    var rawValue: UInt32

#if canImport(Musl) || canImport(Android)
    static let read = EPOLLEvents(rawValue: UInt32(EPOLLIN))
    static let write = EPOLLEvents(rawValue: UInt32(EPOLLOUT))
    static let hup = EPOLLEvents(rawValue: UInt32(EPOLLHUP))
    static let rdhup = EPOLLEvents(rawValue: UInt32(EPOLLRDHUP))
    static let err = EPOLLEvents(rawValue: UInt32(EPOLLERR))
    static let pri = EPOLLEvents(rawValue: UInt32(EPOLLPRI))
    static let edgeTriggered = EPOLLEvents(rawValue: UInt32(EPOLLET))
    static let oneShot = EPOLLEvents(rawValue: UInt32(EPOLLONESHOT))
#else
    static let read = EPOLLEvents(rawValue: EPOLLIN.rawValue)
    static let write = EPOLLEvents(rawValue: EPOLLOUT.rawValue)
    static let hup = EPOLLEvents(rawValue: EPOLLHUP.rawValue)
    static let rdhup = EPOLLEvents(rawValue: EPOLLRDHUP.rawValue)
    static let err = EPOLLEvents(rawValue: EPOLLERR.rawValue)
    static let pri = EPOLLEvents(rawValue: EPOLLPRI.rawValue)
    static let edgeTriggered = EPOLLEvents(rawValue: EPOLLET.rawValue)
    static let oneShot = EPOLLEvents(rawValue: EPOLLONESHOT.rawValue)
#endif

}

private extension Socket.Events {

    func epollEvents(triggerMode: ePoll.TriggerMode) -> EPOLLEvents {
        var events = reduce(EPOLLEvents()) { [$0, $1.epollEvent] }
        if triggerMode == .edge {
            events.insert(.edgeTriggered)
        }
        return events
    }

    static func make(from pollevents: EPOLLEvents) -> Socket.Events {
        var events = Socket.Events()
        if pollevents.contains(.read) {
            events.insert(.read)
        }
        if pollevents.contains(.write) {
            events.insert(.write)
        }
        return events
    }
}

private extension Socket.Event {
    var epollEvent: EPOLLEvents {
        switch self {
        case .read:
            return .read
        case .write:
            return .write
        }
    }
}

#endif
