//
//  Trait+Deadline.swift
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
import Foundation
import Testing

/// Cancels a test that hasn't finished within a duration, and fails it with
/// `SocketError.timeout`. Swift Testing's own `.timeLimit` can't be shorter than a minute.
struct DeadlineTrait: TestTrait, TestScoping {
    var duration: Duration

    func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @concurrent @Sendable () async throws -> Void
    ) async throws {
        let seconds = duration / .seconds(1)
        do {
            try await withDeadline(in: seconds) {
                try await function()
            }
        } catch is CancellationError where !Task.isCancelled {
            throw SocketError.makeTaskTimeout(seconds: seconds)
        }
    }
}

extension Trait where Self == DeadlineTrait {

    /// Fails the test with `SocketError.timeout` if it hasn't finished within `duration`.
    static func deadline(in duration: Duration) -> Self {
        DeadlineTrait(duration: duration)
    }
}
