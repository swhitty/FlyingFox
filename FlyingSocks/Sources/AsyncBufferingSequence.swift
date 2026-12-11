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
where Base: AsyncBufferedSequence, Base.Element: Sendable {

    package typealias Element = Base.Element

    private let storage: Storage

    package init(_ base: Base, suggestedBufferSize: Int = 4096) {
        self.storage = Storage(base: base, suggestedBufferSize: suggestedBufferSize)
    }

    package func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(storage: storage)
    }

    package struct AsyncIterator: AsyncBufferedIteratorProtocol {
        package typealias Buffer = ArraySlice<Element>

        private let storage: Storage

        init(storage: Storage) {
            self.storage = storage
        }

        package mutating func next() async throws -> Element? {
            try await storage.popOne()
        }

        package mutating func nextBuffer(suggested count: Int) async throws -> ArraySlice<Element>? {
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

        private var iterator: Disconnected<Base.AsyncIterator>?    // nil after EOF (or transiently during refill)
        private var buffer: [Element] = []
        private var consumed: Int = 0
        private let suggestedBufferSize: Int

        init(base: Base, suggestedBufferSize: Int) {
            self.iterator = Disconnected(base.makeAsyncIterator())
            self.suggestedBufferSize = suggestedBufferSize
        }

        private var available: Int { buffer.count - consumed }

        func popOne() async throws -> Element? {
            if available == 0, try await refill(suggested: suggestedBufferSize) == false {
                return nil
            }
            let element = buffer[consumed]
            consumed += 1
            return element
        }

        func popBuffer(suggested count: Int) async throws -> ArraySlice<Element>? {
            guard count > 0 else { return [] }
            if available == 0,
               try await refill(suggested: Swift.max(count, suggestedBufferSize)) == false {
                return nil
            }
            let take = Swift.min(count, available)
            let slice = buffer[consumed..<(consumed + take)]
            consumed += take
            return slice
        }

        /// Calls `body` with the buffered elements, refilling the buffer until `body` returns a
        /// result along with the number of elements it consumed. At the end of the base sequence
        /// `body` is called once more with `isComplete` true; if it still returns nil, so does `scan`.
        func scan<T: Sendable>(
            _ body: @Sendable (_ buffer: ArraySlice<Element>, _ isComplete: Bool) throws -> (consumed: Int, result: T)?
        ) async throws -> T? {
            while true {
                if let (count, result) = try body(buffer[consumed...], false) {
                    consumed += count
                    return result
                }
                if try await refill(suggested: suggestedBufferSize, keepingAvailable: true) == false {
                    guard let (count, result) = try body(buffer[consumed...], true) else { return nil }
                    consumed += count
                    return result
                }
            }
        }

        // Returns true when bytes were pulled into the buffer, false at EOF.
        // The iterator is taken out of the actor while its mutating async `nextBuffer`
        // runs. That call is nonsending, so it runs on the actor, which stays free for
        // other calls while it waits; a reentrant refill finds no iterator.
        private func refill(suggested count: Int, keepingAvailable: Bool = false) async throws -> Bool {
            guard let stored = iterator.take() else { return false }
            var iter = stored.consume()
            let chunk: [Element]?
            do {
                chunk = try await iter.nextElements(suggested: count)
            } catch {
                iterator = Disconnected(iter)
                throw error
            }
            guard let chunk, !chunk.isEmpty else {
                return false   // EOF, iterator stays nil
            }
            iterator = Disconnected(iter)
            if keepingAvailable && available > 0 {
                buffer.removeFirst(consumed)
                buffer.append(contentsOf: chunk)
            } else {
                buffer = chunk
            }
            consumed = 0
            return true
        }
    }
}

/// A byte sequence whose buffered bytes can be scanned in place, without reading them one at a time.
package protocol AsyncBufferScanning: Sendable {
    /// Calls `body` with the buffered bytes until it returns a result and the number of bytes it consumed.
    /// See `AsyncBufferingSequence.Storage.scan(_:)`.
    func scanBuffer<T: Sendable>(
        _ body: @Sendable (_ buffer: ArraySlice<UInt8>, _ isComplete: Bool) throws -> (consumed: Int, result: T)?
    ) async throws -> T?
}

extension AsyncBufferingSequence: AsyncBufferScanning where Base.Element == UInt8 {
    package func scanBuffer<T: Sendable>(
        _ body: @Sendable (_ buffer: ArraySlice<UInt8>, _ isComplete: Bool) throws -> (consumed: Int, result: T)?
    ) async throws -> T? {
        try await storage.scan(body)
    }
}
