//
//  DataByteSource.swift
//  FlyingFox
//
//  Distributed under the permissive MIT license
//  Get the latest version from here:
//
//  https://github.com/swhitty/FlyingFox
//

import FlyingSocks
import Foundation
#if !canImport(Darwin)
import Synchronization
#endif

/// Bytes that have all arrived already, read as a connection's buffer reads a socket.
final class DataByteSource: AsyncByteSource {

    private let remaining: Mutex<Data>

    init(_ data: Data) {
        self.remaining = Mutex(data)
    }

    func read(into span: inout OutputSpan<UInt8>) throws -> Bool {
        let bytes = remaining.withLock { data in
            let bytes = Array(data.prefix(span.freeCapacity))
            data.removeFirst(bytes.count)
            return bytes
        }
        for byte in bytes {
            span.append(byte)
        }
        return true
    }

    func waitUntilReady() async throws { }
}

extension AsyncBufferingSequence {

    init(_ data: Data, bufferSize: Int = 4096) {
        self.init(DataByteSource(data), bufferSize: bufferSize)
    }
}
