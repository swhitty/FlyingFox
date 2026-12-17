//
//  Array+OutputSpan.swift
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

package extension Array {

    /// Appends up to `capacity` elements written by `initializer`, in place where the standard
    /// library's `append(addingCapacity:initializingWith:)` is available. Swift 6.2 doesn't have
    /// it, so there the elements are written to a temporary array and copied.
    /// - Parameter allowsInPlace: false always uses the temporary array, so tests can cover it.
    mutating func append<E: Error>(
        addingCapacityIfAvailable capacity: Int,
        allowsInPlace: Bool = true,
        initializingWith initializer: (_ span: inout OutputSpan<Element>) throws(E) -> Void
    ) throws(E) {
#if compiler(>=6.3)
        if allowsInPlace {
            return try append(addingCapacity: capacity, initializingWith: initializer)
        }
#endif
        var failure: E?
        let elements = Array(unsafeUninitializedCapacity: capacity) { buffer, initializedCount in
            var span = OutputSpan(buffer: buffer, initializedCount: 0)
            do throws(E) {
                try initializer(&span)
            } catch {
                failure = error
            }
            initializedCount = span.finalize(for: buffer)
        }
        // like the standard library, keeps what was added before an error
        append(contentsOf: elements)
        if let failure {
            throw failure
        }
    }
}
