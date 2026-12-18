//
//  Trait+DeadlineTests.swift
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

struct DeadlineTraitTests {

    @Test
    func deadline_ThrowsTimeout_WhenTestTakesLonger() async throws {
        let test = try #require(Test.current)

        await #expect(throws: SocketError.makeTaskTimeout(seconds: 0.05)) {
            try await DeadlineTrait.deadline(in: .milliseconds(50)).provideScope(for: test, testCase: nil) {
                try await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
    }

    @Test
    func deadline_Returns_WhenTestFinishesInTime() async throws {
        let test = try #require(Test.current)

        try await DeadlineTrait.deadline(in: .seconds(60)).provideScope(for: test, testCase: nil) {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
    }

    @Test
    func deadline_ThrowsError_WhenTestThrows() async throws {
        let test = try #require(Test.current)

        await #expect(throws: SocketError.disconnected) {
            try await DeadlineTrait.deadline(in: .seconds(60)).provideScope(for: test, testCase: nil) {
                throw SocketError.disconnected
            }
        }
    }
}
