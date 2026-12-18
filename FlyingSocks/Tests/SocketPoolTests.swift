//
//  SocketPoolTests.swift
//  FlyingFox
//
//  Created by Simon Whitty on 12/09/2022.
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

@testable import FlyingSocks
import Foundation
import Testing
#if !canImport(Darwin)
import Synchronization
#endif

struct SocketPoolTests {

    typealias Continuation = IdentifiableContinuation<Void, any Swift.Error>
#if canImport(Darwin)
    @Test
    func kqueuePool() {
        let pool = SocketPool.make(maxEvents: 5)
        #expect(type(of: pool) == SocketPool<kQueue>.self)
    }
#endif

#if canImport(CSystemLinux)
    @Test
    func ePollPool() {
        let pool = SocketPool.make(maxEvents: 5)
        #expect(type(of: pool) == SocketPool<ePoll>.self)
    }
#endif

    @Test
    func poll() {
        let pool: some AsyncSocketPool = .poll()
        #expect(type(of: pool) == SocketPool<Poll>.self)
    }

    @Test
    func queuePrepare() async throws {
        let pool = SocketPool.make()

        #expect(pool.state == nil)

        try await pool.prepare()
        #expect(pool.state == .ready)
    }

    @Test
    func queueRun_ThrowsError_WhenNotReady() async throws {
        let pool = SocketPool.make()

        await #expect(throws: (any Error).self) {
            try await pool.run()
        }
    }

    @Test
    func suspendedSockets_ThrowError_WhenCancelled() async throws {
        let pool = SocketPool.make()
        try await pool.prepare()

        let task = Task {
            let socket = try Socket(domain: AF_UNIX, type: .stream)
            try await pool.suspendSocket(socket, untilReadyFor: .read)
        }

        task.cancel()

        await #expect(throws: CancellationError.self) {
            try await task.value
        }
    }

    @Test
    func cancellingPollingPool_CancelsSuspendedSocket() async throws {
        let pool = SocketPool.make()
        try await pool.prepare()

        _ = Task(timeout: 0.2) {
            try await pool.run()
        }

        let (s1, s2) = try Socket.makeNonBlockingPair()
        await #expect(throws: CancellationError.self) {
            try await pool.suspendSocket(s1, untilReadyFor: .read)
        }

        try s1.close()
        try s2.close()
    }

    @Test
    func cancellingPool_CancelsNewSockets() async throws {
        let pool = SocketPool.make()
        try await pool.prepare()

        let task = Task(timeout: 0.1) {
            try await pool.run()
        }

        try? await task.value

        let socket = try Socket(domain: AF_UNIX, type: .stream)
        await #expect(throws: (any Error).self) {
            try await pool.suspendSocket(socket, untilReadyFor: .read)
        }
    }

    @Test
    func queueNotification_ResumesSocket() async throws {
        let pool = SocketPool.make()
        try await pool.prepare()
        let task = Task { try await pool.run() }
        defer { task.cancel() }

        let socket = try Socket(domain: AF_UNIX, type: .stream)
        defer { try? socket.close() }
        let suspension = Task {
            try await pool.suspendSocket(socket, untilReadyFor: .read)
        }
        try await pool.waitUntilSuspended(socket)

        pool.queue.sendResult(returning: [
            .init(file: socket.file, events: .read, errors: [])
        ])

        await #expect(throws: Never.self) {
            try await suspension.value
        }
    }

    @Test
    func queueNotificationError_ResumesSocket_WithError() async throws {
        let pool = SocketPool.make()
        try await pool.prepare()
        let task = Task { try await pool.run() }
        defer { task.cancel() }

        let socket = try Socket(domain: AF_UNIX, type: .stream)
        defer { try? socket.close() }
        let suspension = Task {
            try await pool.suspendSocket(socket, untilReadyFor: .read)
        }
        try await pool.waitUntilSuspended(socket)

        pool.queue.sendResult(returning: [
            .init(file: socket.file, events: .read, errors: [.endOfFile])
        ])

        await #expect(throws: SocketError.disconnected) {
            try await suspension.value
        }
    }

    @Test
    func secondReader_ThrowsError_LeavingTheFirstSuspended() async throws {
        let pool = SocketPool.make()
        try await pool.prepare()
        let task = Task { try await pool.run() }
        defer { task.cancel() }

        let socket = try Socket(domain: AF_UNIX, type: .stream)
        defer { try? socket.close() }
        let first = Task { try await pool.suspendSocket(socket, untilReadyFor: .read) }
        try await pool.waitUntilSuspended(socket)

        await #expect(throws: (any Error).self) {
            try await pool.suspendSocket(socket, untilReadyFor: .read)
        }
        await #expect(throws: (any Error).self) {
            try await pool.suspendSocket(socket, untilReadyFor: [.read, .write])
        }

        // a second reader that is cancelled must not cancel the first
        let cancelled = Task { try await pool.suspendSocket(socket, untilReadyFor: .read) }
        cancelled.cancel()
        _ = try? await cancelled.value

        #expect(pool.isSuspended(socket))
        pool.queue.sendResult(returning: [
            .init(file: socket.file, events: .read, errors: [])
        ])
        await #expect(throws: Never.self) {
            try await first.value
        }
    }

    @Test
    func cancelledWait_IsRemoved() async throws {
        let pool = SocketPool.make()
        try await pool.prepare()
        let task = Task { try await pool.run() }
        defer { task.cancel() }

        let socket = try Socket(domain: AF_UNIX, type: .stream)
        defer { try? socket.close() }
        let first = Task { try await pool.suspendSocket(socket, untilReadyFor: .read) }
        try await pool.waitUntilSuspended(socket)

        first.cancel()
        await #expect(throws: CancellationError.self) {
            try await first.value
        }
        #expect(!pool.isSuspended(socket))

        // nothing is left waiting to refuse another reader
        let second = Task { try await pool.suspendSocket(socket, untilReadyFor: .read) }
        try await pool.waitUntilSuspended(socket)
        pool.queue.sendResult(returning: [
            .init(file: socket.file, events: .read, errors: [])
        ])
        await #expect(throws: Never.self) {
            try await second.value
        }
    }

    @Test
    func wait_ThrowsCancellationError_WhenAlreadyCancelled() async throws {
        let pool = SocketPool.make()
        try await pool.prepare()
        let task = Task { try await pool.run() }
        defer { task.cancel() }

        let socket = try Socket(domain: AF_UNIX, type: .stream)
        defer { try? socket.close() }
        let wait = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await pool.suspendSocket(socket, untilReadyFor: .read)
        }
        await #expect(throws: CancellationError.self) {
            try await wait.value
        }
        #expect(!pool.isSuspended(socket))
    }

    @Test
    func run_ThrowsCancellationError_WhenCancelledWhileWaiting() async throws {
        let pool = SocketPool.make()
        try await pool.prepare()
        let task = Task { try await pool.run() }

        let socket = try Socket(domain: AF_UNIX, type: .stream)
        defer { try? socket.close() }
        let suspension = Task {
            try await pool.suspendSocket(socket, untilReadyFor: .read)
        }
        defer { suspension.cancel() }

        try await pool.queue.waitUntilWaiting()
        task.cancel()

        await #expect(throws: CancellationError.self) {
            try await task.value
        }
    }

    @Test
    func removeSocket_FailsLaterWaits_UntilSocketIsClosed() async throws {
        let pool = SocketPool.make()
        try await pool.prepare()
        let task = Task { try await pool.run() }
        defer { task.cancel() }

        // nothing is waiting for the socket, as when its task is about to wait
        let socket = try Socket(domain: AF_UNIX, type: .stream)
        await pool.removeSocket(socket)

        await #expect(throws: SocketError.disconnected) {
            try await pool.suspendSocket(socket, untilReadyFor: .read)
        }
        await #expect(throws: SocketError.disconnected) {
            try await pool.suspendSocket(socket, untilReadyFor: .write)
        }

        // closing the socket forgets it, as its descriptor may be reused by another socket
        try await pool.closeSocket(socket)
        let suspension = Task {
            try await pool.suspendSocket(socket, untilReadyFor: .read)
        }
        try await pool.waitUntilSuspended(socket)
        suspension.cancel()
    }

    @Test
    func prepare_ForgetsRemovedSockets() async throws {
        let pool = SocketPool.make()
        try await pool.prepare()
        let task = Task { try await pool.run() }

        let socket = try Socket(domain: AF_UNIX, type: .stream)
        defer { try? socket.close() }
        await pool.removeSocket(socket)
        await #expect(throws: SocketError.disconnected) {
            try await pool.suspendSocket(socket, untilReadyFor: .read)
        }

        // the pool stops before the socket is closed through it
        task.cancel()
        _ = try? await task.value

        try await pool.prepare()
        let suspension = Task {
            try await pool.suspendSocket(socket, untilReadyFor: .read)
        }
        try await pool.waitUntilSuspended(socket)
        suspension.cancel()
    }

    @Test
    func removeSocket_ResumesSuspendedSocket_WithDisconnected() async throws {
        let pool = SocketPool.make()
        try await pool.prepare()
        let task = Task { try await pool.run() }
        defer { task.cancel() }

        let socket = try Socket(domain: AF_UNIX, type: .stream)
        let suspension = Task {
            try await pool.suspendSocket(socket, untilReadyFor: .read)
        }
        try await pool.waitUntilSuspended(socket)

        await pool.removeSocket(socket)

        await #expect(throws: SocketError.disconnected) {
            try await suspension.value
        }
    }

    @Test
    func removeSocket_ResumesReaderAndWriter() async throws {
        let pool = SocketPool.make()
        try await pool.prepare()
        let task = Task { try await pool.run() }
        defer { task.cancel() }

        let socket = try Socket(domain: AF_UNIX, type: .stream)
        defer { try? socket.close() }
        let reader = Task { try await pool.suspendSocket(socket, untilReadyFor: .read) }
        try await pool.waitUntilSuspended(socket)
        let writer = Task { try await pool.suspendSocket(socket, untilReadyFor: .write) }
        try await pool.waitUntilSuspended(socket, for: [.read, .write])

        await pool.removeSocket(socket)

        for task in [reader, writer] {
            await #expect(throws: SocketError.disconnected) {
                try await task.value
            }
        }
        #expect(!pool.isSuspended(socket))
    }

    @Test
    func closeSocket_ClosesSocket_ResumingItWithDisconnected() async throws {
        let pool = SocketPool.make()
        try await pool.prepare()
        let task = Task { try await pool.run() }
        defer { task.cancel() }

        let (socket, peer) = try Socket.makeNonBlockingPair()
        defer { try? peer.close() }
        let suspension = Task {
            try await pool.suspendSocket(socket, untilReadyFor: .read)
        }
        try await pool.waitUntilSuspended(socket)

        try await pool.closeSocket(socket)

        await #expect(throws: SocketError.disconnected) {
            try await suspension.value
        }
        // The other end sees the socket close, once no child process of an exit test running
        // alongside still holds a copy of it.
        var isClosed = false
        for _ in 0..<500 where !isClosed {
            do {
                _ = try peer.read()
            } catch SocketError.disconnected {
                isClosed = true
            } catch {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        #expect(isClosed)
    }

#if canImport(Darwin) || canImport(CSystemLinux)
    @Test
    func pool_CanBeStoppedAndRestarted_Repeatedly() async throws {
        // stop() leaves the queue's wake triggered, so each restart must reset it
        let pool = SocketPool.make(maxEvents: 4)
        let (socket, peer) = try Socket.makeNonBlockingPair()
        defer {
            try? socket.close()
            try? peer.close()
        }

        for _ in 0..<100 {
            try await pool.prepare()
            let run = Task { try await pool.run() }
            let suspended = Task { try await pool.suspendSocket(socket, untilReadyFor: .read) }
            await Task.yield()
            run.cancel()

            #expect(await run.completes(within: 10))
            #expect(await suspended.completes(within: 10))
        }
    }

    @Test
    func removeSocket_WakesSuspendedSocket_BeforeItIsClosed() async throws {
        let pool = makeNativePool(maxEvents: 4)
        try await pool.prepare()
        let run = Task { try await pool.run() }
        defer { run.cancel() }

        let (socket, peer) = try Socket.makeNonBlockingPair()
        defer { try? peer.close() }
        let suspended = Task(timeout: 1) { try await pool.suspendSocket(socket, untilReadyFor: .read) }
        try await pool.waitUntilSuspended(socket)

        // closing the socket would silently drop it from the queue leaving the suspension
        // waiting forever, so the pool must wake it before the socket is closed
        await pool.removeSocket(socket)
        try socket.close()

        await #expect(throws: SocketError.disconnected) {
            try await suspended.value
        }
    }

    @Test
    func reusedDescriptor_IsWoken_AfterTheSuspendedSocketIsReplacedAndCancelled() async throws {
        let pool = makeNativePool(maxEvents: 4)
        try await pool.prepare()
        let run = Task { try await pool.run() }
        defer { run.cancel() }

        let (old, oldPeer) = try Socket.makeNonBlockingPair()
        defer { try? oldPeer.close() }
        let suspended = Task { try await pool.suspendSocket(old, untilReadyFor: .read) }
        try await pool.waitUntilSuspended(old)

        // closing the socket drops it from the queue; cancelling its suspension then fails
        // to remove it, and a socket given the same descriptor must still be woken
        let (reused, peer) = try Socket.makeNonBlockingPair(replacing: old)
        defer {
            try? reused.close()
            try? peer.close()
        }
        suspended.cancel()
        _ = try? await suspended.value

        _ = try peer.write(Data([1]))
        let woken = Task(timeout: 1) { try await pool.suspendSocket(reused, untilReadyFor: .read) }
        await #expect(throws: Never.self) {
            try await woken.value
        }
    }

    @Test
    func readerAndWriter_WaitForTheSameSocket() async throws {
        let pool = makeNativePool(maxEvents: 4)
        try await pool.prepare()
        let run = Task { try await pool.run() }
        defer { run.cancel() }

        let (socket, peer) = try Socket.makeNonBlockingPair()
        defer {
            try? socket.close()
            try? peer.close()
        }
        let reader = Task(timeout: 5) { try await pool.suspendSocket(socket, untilReadyFor: .read) }
        try await pool.waitUntilSuspended(socket)

        // the socket can be written at once, which must leave the reader waiting
        let writer = Task(timeout: 5) { try await pool.suspendSocket(socket, untilReadyFor: .write) }
        await #expect(throws: Never.self) {
            try await writer.value
        }
        #expect(pool.isSuspended(socket))

        _ = try peer.write(Data([1]))
        await #expect(throws: Never.self) {
            try await reader.value
        }
        #expect(!pool.isSuspended(socket))
    }

    @Test
    func socket_IsWoken_EachTimeItIsSuspended() async throws {
        // a one-shot queue must be armed again for each suspension
        let pool = makeNativePool(maxEvents: 4)
        try await pool.prepare()
        let run = Task { try await pool.run() }
        defer { run.cancel() }

        let (socket, peer) = try Socket.makeNonBlockingPair()
        defer {
            try? socket.close()
            try? peer.close()
        }
        for byte in UInt8(0)..<10 {
            let reader = Task(timeout: 5) { try await pool.suspendSocket(socket, untilReadyFor: .read) }
            try await pool.waitUntilSuspended(socket)
            _ = try peer.write(Data([byte]))
            await #expect(throws: Never.self) {
                try await reader.value
            }
            #expect(try socket.read() == byte)
        }
    }

    @Test
    func socket_IsWoken_AfterAnEarlierWaitWasCancelled() async throws {
        // a cancelled wait leaves its event with a one-shot queue, to be notified to nobody
        let pool = makeNativePool(maxEvents: 4)
        try await pool.prepare()
        let run = Task { try await pool.run() }
        defer { run.cancel() }

        let (socket, peer) = try Socket.makeNonBlockingPair()
        defer {
            try? socket.close()
            try? peer.close()
        }
        let cancelled = Task { try await pool.suspendSocket(socket, untilReadyFor: .read) }
        try await pool.waitUntilSuspended(socket)
        cancelled.cancel()
        _ = try? await cancelled.value

        _ = try peer.write(Data([1]))
        try await Task.sleep(nanoseconds: 10_000_000)

        let reader = Task(timeout: 5) { try await pool.suspendSocket(socket, untilReadyFor: .read) }
        await #expect(throws: Never.self) {
            try await reader.value
        }
        #expect(try socket.read() == 1)
    }

    @Test
    func closedPeer_WakesReaderAndWriter() async throws {
        let pool = makeNativePool(maxEvents: 4)
        try await pool.prepare()
        let run = Task { try await pool.run() }
        defer { run.cancel() }

        let (socket, peer) = try Socket.makeNonBlockingPair()
        defer { try? socket.close() }
        while (try? socket.write(Data(repeating: 1, count: 4096))) != nil { }
        let reader = Task(timeout: 5) { try await pool.suspendSocket(socket, untilReadyFor: .read) }
        try await pool.waitUntilSuspended(socket)
        let writer = Task(timeout: 5) { try await pool.suspendSocket(socket, untilReadyFor: .write) }
        try await pool.waitUntilSuspended(socket, for: [.read, .write])

        try peer.close()
        for task in [reader, writer] {
            // resumes or throws disconnected, but must not be left until the timeout
            do {
                try await task.value
            } catch {
                #expect(error as? SocketError == .disconnected)
            }
        }
    }
#endif

    @Test
    func pollPool_WakesSocket_SuspendedWhileIdle() async throws {
        let pool: SocketPool<Poll> = .poll()
        try await pool.prepare()
        let run = Task { try await pool.run() }
        defer { run.cancel() }

        let (socket, peer) = try Socket.makeNonBlockingPair()
        defer {
            try? socket.close()
            try? peer.close()
        }
        for byte in UInt8(0)..<3 {
            try await Task.sleep(nanoseconds: 30_000_000)
            let reader = Task(timeout: 5) { try await pool.suspendSocket(socket, untilReadyFor: .read) }
            try await pool.waitUntilSuspended(socket)
            _ = try peer.write(Data([byte]))
            await #expect(throws: Never.self) {
                try await reader.value
            }
            #expect(try socket.read() == byte)
        }
        #expect(pool.queue.entries.isEmpty)
    }

    @Test(arguments: [PoolExit.notified, .cancelled, .removed, .closed])
    func pollPool_RemovesEventsOfReaderAndWriter(when exit: PoolExit) async throws {
        // `Poll` keeps an entry for each task's events, and one left behind is polled for good
        let pool: SocketPool<Poll> = .poll(interval: .seconds(0.002))
        try await pool.prepare()
        let run = Task { try await pool.run() }
        defer { run.cancel() }

        let (socket, peer) = try Socket.makeNonBlockingPair()
        defer { try? peer.close() }
        // fill the socket so its writer waits too
        while (try? socket.write(Data(repeating: 1, count: 4096))) != nil { }
        let reader = Task { try await pool.suspendSocket(socket, untilReadyFor: .read) }
        try await pool.waitUntilSuspended(socket)
        let writer = Task { try await pool.suspendSocket(socket, untilReadyFor: .write) }
        try await pool.waitUntilSuspended(socket, for: [.read, .write])
        #expect(pool.queue.entries.count == 2)

        switch exit {
        case .notified:
            // readable, and writable once the other end has read
            _ = try peer.write(Data([1]))
            while (try? peer.read(atMost: 4096)) != nil { }
        case .cancelled:
            reader.cancel()
            writer.cancel()
        case .removed:
            await pool.removeSocket(socket)
        case .closed:
            break
        }
        // closed once only: another test may be given the descriptor at once
        try await pool.closeSocket(socket)
        #expect(await reader.completes(within: 10))
        #expect(await writer.completes(within: 10))
        #expect(pool.queue.entries.isEmpty)
    }

    enum PoolExit {
        case notified
        case cancelled
        case removed
        case closed
    }

    @Test
    func pool_CanBeCancelled_WhileAWaitingTaskIsCancelled() async throws {
        // Cancelling a task holds its status lock while the pool's cancellation handler runs,
        // so the pool must not resume that task while holding its own lock.
        for _ in 0..<200 {
            let pool = SocketPool.make()
            try await pool.prepare()
            let run = Task { try await pool.run() }
            let (socket, peer) = try Socket.makeNonBlockingPair()
            let reader = Task { try await pool.suspendSocket(socket, untilReadyFor: .read) }
            try await pool.waitUntilSuspended(socket)

            let cancelling = Task.detached { run.cancel() }
            reader.cancel()
            await cancelling.value

            #expect(await run.completes(within: 10))
            #expect(await reader.completes(within: 10))
            try socket.close()
            try peer.close()
        }
    }

    @Test
    func pollPool_CanBeCancelled_AtAnyTime() async throws {
        // cancelling while the queue polls must not leave its thread waiting for a socket
        for delay in UInt64(0)..<60 {
            let pool: SocketPool<Poll> = .poll(interval: .seconds(0.002))
            try await pool.prepare()
            let run = Task { try await pool.run() }
            let (socket, peer) = try Socket.makeNonBlockingPair()
            let reader = Task { try await pool.suspendSocket(socket, untilReadyFor: .read) }
            try await Task.sleep(nanoseconds: delay * 50_000)
            reader.cancel()
            run.cancel()
            #expect(await run.completes(within: 10))
            #expect(await reader.completes(within: 10))
            try socket.close()
            try peer.close()
        }
    }

    @Test
    func pollPool_CanBeCancelled_WhileIdle() async throws {
        let pool: SocketPool<Poll> = .poll()
        try await pool.prepare()
        let run = Task { try await pool.run() }
        try await Task.sleep(nanoseconds: 30_000_000)
        run.cancel()
        #expect(await run.completes(within: 10))
    }
}

#if canImport(Darwin) || canImport(CSystemLinux)
#if canImport(Darwin)
private func makeNativePool(maxEvents limit: Int) -> SocketPool<kQueue> {
    .kQueue(maxEvents: limit)
}
#else
private func makeNativePool(maxEvents limit: Int) -> SocketPool<ePoll> {
    .ePoll(maxEvents: limit)
}
#endif

private extension Socket {
    /// A connected pair whose first socket takes over `socket`'s descriptor, closing it, as
    /// a new socket can be given the descriptor of one just closed. `dup2` closes and
    /// replaces in one step, so no other socket can be given the descriptor in between.
    static func makeNonBlockingPair(replacing socket: Socket) throws -> (Socket, Socket) {
        let (first, second) = try Socket.makeNonBlockingPair()
        guard dup2(first.file.rawValue, socket.file.rawValue) != -1 else {
            throw SocketError.makeFailed("dup2")
        }
        try first.close()
        return (Socket(file: socket.file), second)
    }
}
#endif

private extension Task where Failure == any Error {

    /// Whether the task completes within the timeout. Unlike `withThrowingTimeout`, this returns
    /// on timeout without waiting for the task, so a task that never completes fails the test
    /// instead of hanging it.
    func completes(within seconds: TimeInterval) async -> Bool {
        let (stream, continuation) = AsyncStream<Bool>.makeStream()
        let waiter = Task<Void, Never> {
            _ = await result
            continuation.yield(true)
        }
        let timer = Task<Void, Never> {
            try? await Task<Never, Never>.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            continuation.yield(false)
        }
        var iterator = stream.makeAsyncIterator()
        let completed = await iterator.next() ?? false
        continuation.finish()
        timer.cancel()
        _ = waiter
        return completed
    }
}

private extension SocketPool {

    /// Waits until tasks are suspended waiting for all of `events`.
    func waitUntilSuspended(_ socket: Socket, for events: Socket.Events, timeout: TimeInterval = 5) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while suspendedEvents(for: socket) != events {
            guard Date() < deadline else {
                throw SocketError.makeTaskTimeout(seconds: timeout)
            }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
    }
}

private extension SocketPool where Queue == MockEventQueue  {
    static func make() -> Self {
        .init(queue: MockEventQueue())
    }
}

final class MockEventQueue: EventQueue, Sendable {

    private let storage = Mutex(Storage())
    private let semaphore = DispatchSemaphore(value: 0)

    private struct Storage {
        var state: State?
        var isWaiting = false
        var result: Result<[EventNotification], any Error>?
    }

    var state: State? {
        storage.withLock { $0.state }
    }

    enum State {
        case open
        case stopped
        case closed
    }

    func sendResult(returning success: [EventNotification]) {
        deliver(.success(success))
    }

    func sendResult(throwing error: some Error) {
        deliver(.failure(error))
    }

    /// Suspends until `getNotifications()` is blocked waiting for a result.
    func waitUntilWaiting(timeout: TimeInterval = 5) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !storage.withLock({ $0.isWaiting }) {
            guard Date() < deadline else { throw TimeoutError() }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
    }

    func addEvents(_ events: Socket.Events, for socket: Socket.FileDescriptor) throws {

    }

    func removeEvents(_ events: Socket.Events, for socket: Socket.FileDescriptor) throws {

    }

    func open() throws {
        try storage.withLock {
            guard ($0.state == nil || $0.state == .closed) else { throw InvalidStateError() }
            $0.state = .open
        }
    }

    func stop() throws {
        try storage.withLock {
            guard $0.state == .open else { throw InvalidStateError() }
            $0.state = .stopped
        }
        // as kQueue and ePoll fail a stopped wait
        deliver(.failure(SocketError.disconnected))
    }

    func close() throws {
        try storage.withLock {
            guard $0.state == .stopped else { throw InvalidStateError() }
            $0.state = .closed
        }
    }

    func getNotifications() throws -> [EventNotification] {
        let mustWait = storage.withLock {
            guard $0.result == nil else { return false }
            $0.isWaiting = true
            return true
        }
        if mustWait {
            semaphore.wait()
        }
        let result = storage.withLock { storage in
            defer { storage.result = nil }
            return storage.result!
        }
        return try result.get()
    }

    // Stores the result, waking getNotifications() if it is blocked. Clearing isWaiting
    // here means a waiter is only ever signalled once.
    private func deliver(_ result: Result<[EventNotification], any Error>) {
        let shouldSignal = storage.withLock {
            $0.result = result
            guard $0.isWaiting else { return false }
            $0.isWaiting = false
            return true
        }
        if shouldSignal {
            semaphore.signal()
        }
    }

    private struct InvalidStateError: Error { }
    private struct TimeoutError: Error { }
}

extension Socket.FileDescriptor {
    static let validMock = Socket.FileDescriptor(rawValue: 999)
}
