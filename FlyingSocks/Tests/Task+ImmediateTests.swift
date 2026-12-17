//
//  Task+ImmediateTests.swift
//  FlyingFox
//
//  Created by Simon Whitty on 17/12/2026.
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
import Testing

struct TaskImmediateTests {

    @Test(arguments: [true, false])
    func returnsValue(allowsImmediate: Bool) async throws {
        let task = Task.immediateIfAvailable(allowsImmediate: allowsImmediate) {
            await Task.yield()
            return "Fish"
        }
        #expect(try await task.value == "Fish")
    }

    @Test(arguments: [true, false])
    func throwsError(allowsImmediate: Bool) async {
        let task = Task<Void, any Error>.immediateIfAvailable(allowsImmediate: allowsImmediate) {
            throw SocketError.disconnected
        }
        await #expect(throws: SocketError.disconnected) {
            try await task.value
        }
    }

    @Test(arguments: [true, false]) @MainActor
    func inheritsCallersActor(allowsImmediate: Bool) async throws {
        let task = Task.immediateIfAvailable(allowsImmediate: allowsImmediate) {
            MainActor.assertIsolated()
            await Task.yield()
            MainActor.assertIsolated()
        }
        try await task.value
    }

    @Test @MainActor
    func fallback_DoesNotStart_UntilCallerSuspends() async throws {
        var isStarted = false
        let task = Task.immediateIfAvailable(allowsImmediate: false) {
            isStarted = true
        }
        #expect(!isStarted)
        try await task.value
        #expect(isStarted)
    }
}
