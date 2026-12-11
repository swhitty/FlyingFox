//
//  TaskCancellerTests.swift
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


@testable import FlyingFox
import FlyingSocks
import Testing

struct TaskCancellerTests {

    @Test
    func run_ReturnsBodyResult() async throws {
        let canceller = TaskCanceller()
        #expect(try await canceller.run { 42 } == 42)
        #expect(!Task.isCancelled)
    }

    @Test
    func run_ThrowsBodyError() async {
        let canceller = TaskCanceller()
        await #expect(throws: SocketError.disconnected) {
            try await canceller.run { throw SocketError.disconnected }
        }
    }

    @Test
    func run_Throws_WhenAlreadyCancelled() async {
        let canceller = TaskCanceller()
        canceller.cancel()
        await #expect(throws: CancellationError.self) {
            try await canceller.run { 42 }
        }
        #expect(!Task.isCancelled)
    }

    @Test
    func cancel_CancelsTheRunningTask() async throws {
        let canceller = TaskCanceller()
        let task = Task {
            try await canceller.run {
                try await Task.sleep(for: .seconds(10))
            }
        }
        try await Task.sleep(for: .milliseconds(50))
        canceller.cancel()

        await #expect(throws: CancellationError.self) {
            try await task.value
        }
    }

    @Test
    func cancel_AfterRun_DoesNotCancelTheTask() async throws {
        let canceller = TaskCanceller()
        _ = try await canceller.run { 42 }
        canceller.cancel()
        #expect(!Task.isCancelled)
        #expect(canceller.isCancelled)
    }
}
