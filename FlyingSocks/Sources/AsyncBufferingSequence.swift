//
//  AsyncBufferingSequence.swift
//  FlyingFox
//
//  Wraps an AsyncBufferedSequence with a shared in-memory buffer so that
//  multiple iterators created from the same wrapper consume from the same
//  underlying stream without losing bytes pulled-but-not-yet-consumed when
//  one iterator is dropped.
//
//  Distributed under the permissive MIT license.
//

#if !canImport(Darwin)
import Synchronization
#endif

/// AsyncBufferedSequence that adds a shared in-memory buffer over a base
/// sequence. Bytes pulled from the base by one iterator remain available to
/// subsequent iterators on the same wrapper — required when a consumer
/// (e.g. the HTTP decoder) constructs multiple iterators against the same
/// stream and must not lose bytes between them.
///
/// This is consuming, not replaying: each byte is returned to exactly one
/// `next()` / `nextBuffer(suggested:)` call across all iterators.
package struct AsyncBufferingSequence<Base>: AsyncBufferedSequence, Sendable
where Base: AsyncBufferedSequence, Base.Element == UInt8 {

    package typealias Element = UInt8

    private let storage: Storage

    package init(_ base: Base, suggestedBufferSize: Int = 4096) {
        self.storage = Storage(base: base, suggestedBufferSize: suggestedBufferSize)
    }

    package func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(storage: storage)
    }

    package struct AsyncIterator: AsyncBufferedIteratorProtocol {
        package typealias Buffer = ArraySlice<UInt8>

        private let storage: Storage

        init(storage: Storage) {
            self.storage = storage
        }

        package mutating func next() async throws -> UInt8? {
            try await storage.popOne()
        }

        package mutating func nextBuffer(suggested count: Int) async throws -> ArraySlice<UInt8>? {
            try await storage.popBuffer(suggested: count)
        }
    }

    /// Calls `body` with the buffered bytes, in place, until it returns the number of bytes it
    /// consumed. While `body` returns nil the buffer is refilled, keeping its bytes, and `body`
    /// is called again. At the end of the base sequence `body` is called once more with
    /// `isComplete` true.
    /// - Returns: false when the base sequence ended and `body` still returned nil.
    package func scanBuffer(
        _ body: (_ buffer: ArraySlice<UInt8>, _ isComplete: Bool) throws -> Int?
    ) async throws -> Bool {
        try await storage.scan(body)
    }
}

extension AsyncBufferingSequence {

    /// Storage backing one or more iterators against a base sequence.
    ///
    /// Designed for *serial* consumption (e.g. one connection's parser at a time). A read
    /// the buffer can satisfy takes its bytes under the lock and returns without
    /// suspending. The lock can't be held while waiting for the base, so a refill marks
    /// the buffer as reading, awaits the base, then appends its bytes; a second read
    /// that needs the base during that time is a programmer error.
    final class Storage: Sendable {

        // The bytes are kept apart from the generic base iterator, so the code reading
        // them is not generic and needs no specialising for each `Base`.
        private let buffer = Mutex(BufferedBytes())
        private let suggestedBufferSize: Int
        // Only the read that began under the buffer's lock uses the iterator, until it ends there.
        private nonisolated(unsafe) var iterator: Base.AsyncIterator?    // nil after the end

        init(base: Base, suggestedBufferSize: Int) {
            self.iterator = base.makeAsyncIterator()
            self.suggestedBufferSize = suggestedBufferSize
        }

        func popOne() async throws -> UInt8? {
            while true {
                if let byte = buffer.withLock({ $0.popFirst() }) {
                    return byte
                }
                guard try await refill(suggested: suggestedBufferSize) else { return nil }
            }
        }

        func popBuffer(suggested count: Int) async throws -> ArraySlice<UInt8>? {
            guard count > 0 else { return [] }
            while true {
                if let slice = buffer.withLock({ $0.popFirst(count) }) {
                    return slice
                }
                guard try await refill(suggested: Swift.max(count, suggestedBufferSize)) else { return nil }
            }
        }

        func scan(_ body: (_ buffer: ArraySlice<UInt8>, _ isComplete: Bool) throws -> Int?) async throws -> Bool {
            while true {
                if try buffer.withLock({ try $0.scan(body, isComplete: false) }) {
                    return true
                }
                guard try await refill(suggested: suggestedBufferSize, keepingAvailable: true) else {
                    return try buffer.withLock { try $0.scan(body, isComplete: true) }
                }
            }
        }

        // Returns true when bytes were pulled into the buffer, false at the end of the base.
        private func refill(suggested count: Int, keepingAvailable: Bool = false) async throws -> Bool {
            guard buffer.withLock({ $0.beginRead() }) else { return false }
            var chunk: Base.AsyncIterator.Buffer?
            var isFinished = false
            defer {
                buffer.withLock {
                    $0.endRead(appending: chunk, keepingAvailable: keepingAvailable, isFinished: isFinished)
                }
            }
            chunk = try await iterator?.nextBuffer(suggested: count)
            guard let chunk, !chunk.isEmpty else {
                iterator = nil
                isFinished = true
                return false
            }
            return true
        }
    }
}

/// The bytes an `AsyncBufferingSequence` has read from its base and not yet returned.
private struct BufferedBytes: Sendable {
    private var bytes = [UInt8]()
    private var consumed = 0
    private var isReading = false
    private var isFinished = false

    private var available: Int { bytes.count - consumed }

    /// Returns false once the base has ended. Beginning a read during another is a programmer error.
    mutating func beginRead() -> Bool {
        guard !isFinished else { return false }
        precondition(!isReading, "AsyncBufferingSequence supports one reader at a time")
        isReading = true
        return true
    }

    mutating func endRead(appending chunk: (some Collection<UInt8>)?, keepingAvailable: Bool, isFinished: Bool) {
        isReading = false
        self.isFinished = isFinished
        guard let chunk, !chunk.isEmpty else { return }
        if keepingAvailable && available > 0 {
            bytes.removeFirst(consumed)
        } else {
            bytes.removeAll(keepingCapacity: true)
        }
        bytes.append(contentsOf: chunk)
        consumed = 0
    }

    mutating func popFirst() -> UInt8? {
        guard available > 0 else { return nil }
        defer { consumed += 1 }
        return bytes[consumed]
    }

    mutating func popFirst(_ count: Int) -> ArraySlice<UInt8>? {
        guard available > 0 else { return nil }
        let take = Swift.min(count, available)
        defer { consumed += take }
        return bytes[consumed..<(consumed + take)]
    }

    mutating func scan(_ body: (_ buffer: ArraySlice<UInt8>, _ isComplete: Bool) throws -> Int?, isComplete: Bool) throws -> Bool {
        guard let count = try body(bytes[consumed...], isComplete) else { return false }
        consumed += count
        return true
    }
}
