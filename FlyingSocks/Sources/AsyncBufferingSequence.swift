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
}

extension AsyncBufferingSequence {

    /// Storage actor backing one or more iterators against a base sequence.
    ///
    /// Designed for *serial* consumption from a single task graph (e.g. one
    /// connection at a time): the actor's isolation guarantees a single in-flight
    /// `refill` per wrapper, and the iterators created from `makeAsyncIterator()`
    /// share the same backing buffer so bytes pulled from the base are never lost
    /// between iterators.
    final actor Storage {

        private var iterator: Base.AsyncIterator?    // nil after EOF (or transiently during refill)
        // The bytes are kept in a type that isn't generic, so the code reading them
        // needs no specialising for each `Base`.
        private var buffer = BufferedBytes()
        private let suggestedBufferSize: Int

        init(base: Base, suggestedBufferSize: Int) {
            self.iterator = base.makeAsyncIterator()
            self.suggestedBufferSize = suggestedBufferSize
        }

        func popOne() async throws -> UInt8? {
            if buffer.isEmpty, try await refill(suggested: suggestedBufferSize) == false {
                return nil
            }
            return buffer.popFirst()
        }

        func popBuffer(suggested count: Int) async throws -> ArraySlice<UInt8>? {
            guard count > 0 else { return [] }
            if buffer.isEmpty,
               try await refill(suggested: Swift.max(count, suggestedBufferSize)) == false {
                return nil
            }
            return buffer.popFirst(count)
        }

        /// Calls `body` with the buffered bytes, refilling the buffer until `body` returns a
        /// result along with the number of bytes it consumed. At the end of the base sequence
        /// `body` is called once more with `isComplete` true; if it still returns nil, so does `scan`.
        func scan<T: Sendable>(
            _ body: @Sendable (_ buffer: ArraySlice<UInt8>, _ isComplete: Bool) throws -> (consumed: Int, result: T)?
        ) async throws -> T? {
            while true {
                if let result = try buffer.scan(body, isComplete: false) {
                    return result
                }
                if try await refill(suggested: suggestedBufferSize, keepingAvailable: true) == false {
                    return try buffer.scan(body, isComplete: true)
                }
            }
        }

        // Returns true when bytes were pulled into the buffer, false at EOF.
        // The iterator is taken out of the actor while its mutating async `nextBuffer`
        // runs. That call is nonsending, so it runs on the actor, which stays free for
        // other calls while it waits; a reentrant refill finds no iterator.
        private func refill(suggested count: Int, keepingAvailable: Bool = false) async throws -> Bool {
            guard var iter = iterator.take() else { return false }
            let chunk: Base.AsyncIterator.Buffer?
            do {
                chunk = try await iter.nextBuffer(suggested: count)
            } catch {
                iterator = iter
                throw error
            }
            guard let chunk, !chunk.isEmpty else {
                return false   // EOF, iterator stays nil
            }
            iterator = iter
            buffer.append(chunk, keepingAvailable: keepingAvailable)
            return true
        }
    }
}

extension AsyncBufferingSequence {
    /// Calls `body` with the buffered bytes, in place, until it returns a result and the number
    /// of bytes it consumed. See `Storage.scan(_:)`.
    package func scanBuffer<T: Sendable>(
        _ body: @Sendable (_ buffer: ArraySlice<UInt8>, _ isComplete: Bool) throws -> (consumed: Int, result: T)?
    ) async throws -> T? {
        try await storage.scan(body)
    }
}

/// The bytes an `AsyncBufferingSequence` has read from its base and not yet returned.
private struct BufferedBytes: Sendable {
    private var bytes = [UInt8]()
    private var consumed = 0

    private var available: Int { bytes.count - consumed }

    var isEmpty: Bool { available == 0 }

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

    mutating func scan<T>(
        _ body: (_ buffer: ArraySlice<UInt8>, _ isComplete: Bool) throws -> (consumed: Int, result: T)?,
        isComplete: Bool
    ) throws -> T? {
        guard let (count, result) = try body(bytes[consumed...], isComplete) else { return nil }
        consumed += count
        return result
    }

    mutating func append(_ chunk: some Collection<UInt8>, keepingAvailable: Bool) {
        if keepingAvailable && available > 0 {
            bytes.removeFirst(consumed)
        } else {
            bytes.removeAll(keepingCapacity: true)
        }
        bytes.append(contentsOf: chunk)
        consumed = 0
    }
}
