//
//  TaskCanceller.swift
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


import FlyingSocks
#if !canImport(Darwin)
import Synchronization
#endif

/// Lets another task cancel work running inline in the current task, but only while it runs.
///
/// `run(_:)` records the current task while `body` runs, and `cancel()` cancels the recorded task.
/// Cancellation can't be undone, so once `cancel()` has been called, `run(_:)` throws
/// `CancellationError` instead of returning, including when `body` had already finished.
/// One `run(_:)` at a time.
final class TaskCanceller: Sendable {
    private let state = Mutex(State())

    private struct State {
        var isCancelled = false
        var task: RunningTask?
    }

    // The task inside `run(_:)`. It is recorded and cleared under the lock, so `cancel()`
    // only cancels it while it is still inside `run(_:)`.
    private struct RunningTask: @unchecked Sendable {
        let task: UnsafeCurrentTask
    }

    var isCancelled: Bool {
        state.withLock { $0.isCancelled }
    }

    func cancel() {
        state.withLock {
            $0.isCancelled = true
            $0.task?.task.cancel()
        }
    }

    func run<T>(_ body: () async throws -> T) async throws -> T {
        let isStarted = withUnsafeCurrentTask { task in
            state.withLock {
                precondition($0.task == nil, "one run(_:) at a time")
                guard !$0.isCancelled else { return false }
                $0.task = task.map(RunningTask.init)
                return true
            }
        }
        guard isStarted else { throw CancellationError() }

#if os(Linux) && !compiler(>=6.5)
        // Before Swift 6.5, the Linux runtime runs a long-lived task that never yields about
        // 10% slower under load: an HTTP server benchmark with 4 CPUs recovers it by yielding
        // once per request. Swift 6.5 and Darwin show no gain.
        await Task.yield()
#endif

        let result: Result<T, any Error>
        do {
            result = .success(try await body())
        } catch {
            result = .failure(error)
        }
        let isCancelled = state.withLock {
            $0.task = nil
            return $0.isCancelled
        }
        // a cancel that arrived after `body` finished still cancelled this task
        if isCancelled { throw CancellationError() }
        return try result.get()
    }
}
