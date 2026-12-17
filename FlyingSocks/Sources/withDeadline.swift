//
//  withDeadline.swift
//  FlyingFox
//
//  Created by Simon Whitty on 14/11/2026.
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

#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif
#if !canImport(Darwin)
import Synchronization
#endif

// `withDeadline` from SE-0526, which comes to the Concurrency module in Swift 6.5:
// https://github.com/swiftlang/swift-evolution/blob/main/proposals/0526-deadline.md
//
// FlyingSocks and FlyingFox call this one function, on every platform and compiler. It isn't
// forwarded to the standard library's, which starts a timer and waits for it to finish even
// when the body never suspends. HTTP handlers often don't suspend, and this is several times
// faster for them.
//
// Its `TimeInterval` parameter never matches the standard library's `Duration` and `Clock`
// forms, so calls can't be ambiguous, whichever compiler builds them.
//
// Like the proposal, when the deadline expires the body is cancelled, and `withDeadline`
// returns or throws whatever the body does in response. There is no timeout error: a body
// that stops when cancelled typically throws `CancellationError`.
//
// It differs from the proposal:
// - The body runs in a child task inheriting the caller's isolation, which is what gets
//   cancelled. The proposal runs it inline with runtime support that cancels only the body.
// - The body starts immediately, on the caller's thread, where `Task.immediate` is available.
//   If it returns without suspending no deadline task is created. Until it first suspends,
//   the timeout doesn't start, and a cancellation of the caller can't reach it.
// - `isolation: isolated (any Actor)? = #isolation` stands in for `nonisolated(nonsending)`.
// - Untyped `throws`, and a Copyable `Return`, because a Task's result must be Copyable and
//   its failure `any Error`.

/// Runs `body`, cancelling it if it hasn't completed within `timeout` seconds.
///
/// Waits for `body` to return after cancelling it, so this can run past the deadline
/// if `body` doesn't respond to cancellation promptly. The timeout starts when `body`
/// first suspends, so it never applies to a body that doesn't.
package func withDeadline<Return>(
    in timeout: TimeInterval,
    isolation: isolated (any Actor)? = #isolation,
    body: () async throws -> sending Return
) async throws -> sending Return {
    let nanoseconds = UInt64(Swift.max(0, timeout) * 1_000_000_000)
    return try await withDeadline(
        isolation: isolation,
        sleep: { try await Task.sleep(nanoseconds: nanoseconds) },
        body: body
    ).value
}

// Returns the result boxed: Swift 6.0 doesn't treat a `sending` result forwarded through
// another function as disconnected, but does when it's unboxed by the caller.
private func withDeadline<Return>(
    isolation: isolated (any Actor)?,
    sleep: @escaping @Sendable () async throws -> Void,
    body: () async throws -> sending Return
) async throws -> UncheckedSendable<Return> {
    try await withoutActuallyEscaping(body) { escapingBody in
        let isCallerCancelled = Task.isCancelled
        let completion = Completion()
        let bodyTask = Task.immediateIfAvailable {
            // capturing `isolation` runs the body on the caller's actor
            defer { _ = isolation }
            defer { completion.isComplete.withLock { $0 = true } }
            if isCallerCancelled {
                withUnsafeCurrentTask { $0?.cancel() }
            }
            return try await UncheckedSendable(escapingBody())
        }
        if completion.isComplete.withLock({ $0 }) {
            return try await bodyTask.value
        }
        let deadlineTask = Task {
            try await sleep()
            bodyTask.cancel()
        }
        let result = await withTaskCancellationHandler {
            await bodyTask.result
        } onCancel: {
            bodyTask.cancel()
        }
        // cancelled without waiting for it: its sleep ends as soon as it's cancelled
        deadlineTask.cancel()
        return try result.get()
    }
}

// Carries the body's `sending` result out of `bodyTask`. A Task's result must be
// Copyable, so `Disconnected` (which is ~Copyable) can't be used here; the value is
// read exactly once, by the caller that receives it as `sending`.
private struct UncheckedSendable<Value>: @unchecked Sendable {
    var value: Value

    init(_ value: consuming sending Value) {
        self.value = value
    }
}

// Whether the body has returned: a Task can't be asked without awaiting it.
// Needs the lock, though a plain `var` compiles: with no isolation, a body that suspended can
// return on another thread while the caller is checking.
private final class Completion: Sendable {
    let isComplete = Mutex(false)
}
