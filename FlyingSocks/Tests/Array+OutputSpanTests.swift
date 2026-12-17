//
//  Array+OutputSpanTests.swift
//  FlyingFox
//
//  Distributed under the permissive MIT license
//  Get the latest version from here:
//
//  https://github.com/swhitty/FlyingFox
//

@testable import FlyingSocks
import Testing

struct ArrayOutputSpanTests {

    @Test(arguments: [true, false])
    func append_addsElementsWritten(allowsInPlace: Bool) {
        var array = [1]
        array.append(addingCapacityIfAvailable: 4, allowsInPlace: allowsInPlace) { span in
            span.append(2)
            span.append(3)
        }
        #expect(array == [1, 2, 3])
    }

    @Test(arguments: [true, false])
    func append_canAddNothing(allowsInPlace: Bool) {
        var array = [1]
        array.append(addingCapacityIfAvailable: 4, allowsInPlace: allowsInPlace) { _ in }
        #expect(array == [1])
    }

    @Test(arguments: [true, false])
    func append_offersRequestedCapacity(allowsInPlace: Bool) {
        var array = [1]
        var capacity = 0
        array.append(addingCapacityIfAvailable: 4, allowsInPlace: allowsInPlace) { span in
            capacity = span.freeCapacity
        }
        #expect(capacity == 4)
    }

    @Test(arguments: [true, false])
    func append_keepsElementsWritten_whenErrorIsThrown(allowsInPlace: Bool) {
        var array = [1]
        #expect(throws: CancellationError.self) {
            try array.append(addingCapacityIfAvailable: 4, allowsInPlace: allowsInPlace) { span in
                span.append(2)
                throw CancellationError()
            }
        }
        #expect(array == [1, 2])
    }
}
