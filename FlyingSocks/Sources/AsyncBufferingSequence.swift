//
//  AsyncBufferingSequence.swift
//  FlyingFox
//
//  Wraps a source of bytes, such as a socket, with a shared in-memory buffer
//  so that multiple iterators created from the same wrapper consume from the
//  same underlying stream without losing bytes pulled-but-not-yet-consumed
//  when one iterator is dropped.
//
//  Distributed under the permissive MIT license.
//

#if !canImport(Darwin)
import Synchronization
#endif

/// A source of bytes that can be read straight into memory the caller owns.
///
/// Reading and waiting are separate so the memory can be behind a lock: it's only borrowed
/// for a read, which never waits.
package protocol AsyncByteSource: Sendable {

    /// Appends what has arrived, up to the span's free capacity.
    /// - Returns: false when nothing has arrived yet. Returning true without appending any
    ///   bytes ends the source.
    func read(into span: inout OutputSpan<UInt8>) throws -> Bool

    /// Suspends until it's worth reading again.
    func waitUntilReady() async throws
}

/// AsyncBufferedSequence that adds a shared in-memory buffer over a source of
/// bytes. Bytes pulled from the source by one iterator remain available to
/// subsequent iterators on the same wrapper — required when a consumer
/// (e.g. the HTTP decoder) constructs multiple iterators against the same
/// stream and must not lose bytes between them.
///
/// This is consuming, not replaying: each byte is returned to exactly one
/// `next()` / `nextBuffer(suggested:)` call across all iterators.
package struct AsyncBufferingSequence: AsyncBufferedSequence, Sendable {
    package typealias Element = UInt8

    private let storage: Storage

    /// - Parameter readAgains: How many times a read that finds nothing yields and reads again
    ///   before it waits for the source. Each wait starts from the fewest. A read again that
    ///   finds bytes raises the count to the most, and a wait where every one missed halves it.
    package init(
        _ source: some AsyncByteSource,
        bufferSize: Int = 4096,
        readAgains: ClosedRange<Int> = AsyncBufferingSequence.defaultReadAgains
    ) {
        self.storage = Storage(source: source, bufferSize: bufferSize, readAgains: readAgains)
    }

    /// Reading again pays when the server's threads are all busy, as the next bytes arrive while
    /// other tasks run: measured on Linux with 4 CPUs. With cores to spare the yield returns
    /// before the bytes arrive, and waiting at once is faster: measured on macOS.
    package static var defaultReadAgains: ClosedRange<Int> {
    #if canImport(Darwin)
        return 0...0
    #elseif os(Linux)
        return 1...8
    #else
        return 1...1
    #endif
    }

    package func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(storage: storage)
    }

    package struct AsyncIterator: AsyncBufferedIteratorProtocol {
        fileprivate let storage: Storage

        package mutating func next() async throws -> UInt8? {
            try await storage.withBytes { bytes, _ in bytes.popFirst() }
        }

        package mutating func nextBuffer(suggested count: Int) async throws -> ArraySlice<UInt8>? {
            guard count > 0 else { return [] }
            return try await storage.withBytes { bytes, _ in bytes.popFirst(count) }
        }
    }

    /// Calls `body` with the buffered bytes, in place, until it returns the number of bytes it
    /// consumed. While `body` returns nil the buffer is refilled, keeping its bytes, and `body`
    /// is called again. At the end of the source `body` is called once more with `isComplete` true.
    /// - Returns: false when the source ended and `body` still returned nil.
    package func scanBuffer(
        _ body: (_ buffer: Span<UInt8>, _ isComplete: Bool) throws -> Int?
    ) async throws -> Bool {
        try await storage.withBytes { try $0.scan(body, isComplete: $1) } != nil
    }
}

private extension AsyncBufferingSequence {

    /// Storage backing one or more iterators against a source.
    ///
    /// Designed for *serial* consumption (e.g. one connection's parser at a time). Reading
    /// the source never waits, so bytes that have arrived are read and returned under the
    /// lock. Only waiting for more happens without it; a second read that needs the source
    /// during that time is a programmer error.
    final class Storage: Sendable {
        private let buffer: Mutex<BufferedBytes>
        private let source: any AsyncByteSource

        init(source: some AsyncByteSource, bufferSize: Int, readAgains: ClosedRange<Int>) {
            self.buffer = Mutex(BufferedBytes(size: bufferSize, readAgains: readAgains))
            self.source = source
        }

        /// Returns the first result of `body` that isn't nil, reading more bytes before each
        /// further call. When the source has ended, returns what `body` does with `isComplete` true.
        func withBytes<T: Sendable>(
            _ body: (_ bytes: inout BufferedBytes, _ isComplete: Bool) throws -> T?
        ) async throws -> T? {
            var isWaiting = false
            var misses = 0
            while true {
                let (next, readAgains) = try buffer.withLock {
                    if isWaiting { $0.endWaiting() }
                    let next = try $0.next(from: source, body)
                    let readAgains = $0.readAgains
                    switch next {
                    case .result:
                        if misses > 0 { $0.readAgainFoundBytes() }
                    case .wait:
                        if misses == readAgains { $0.readAgainsMissed() }
                    }
                    return (next, readAgains)
                }
                switch next {
                case .result(let result):
                    return result
                case .wait:
                    isWaiting = true
                }
                // let other tasks run and read again, where that costs less than waiting
                if misses < readAgains {
                    misses += 1
                    await Task.yield()
                    continue
                }
                misses = 0
                do {
                    try await source.waitUntilReady()
                } catch {
                    buffer.withLock { $0.endWaiting() }
                    throw error
                }
            }
        }
    }
}

/// The bytes an `AsyncBufferingSequence` has read from its source and not yet returned.
private struct BufferedBytes: Sendable {
    private let size: Int
    private var bytes = [UInt8]()
    private var consumed = 0
    private var isWaiting = false
    private var isComplete = false
    private let readAgainsAllowed: ClosedRange<Int>
    /// How many times the next read that finds nothing is tried again before waiting.
    private(set) var readAgains: Int

    init(size: Int, readAgains: ClosedRange<Int>) {
        self.size = size
        self.readAgainsAllowed = readAgains
        self.readAgains = readAgains.lowerBound
        bytes.reserveCapacity(size)
    }

    enum Next<T: Sendable>: Sendable {
        case result(T?)
        case wait
    }

    /// Calls `body` until it returns a result, reading between calls. Returns `wait` when
    /// nothing has arrived, until `endWaiting()`.
    mutating func next<T>(
        from source: some AsyncByteSource,
        _ body: (_ bytes: inout BufferedBytes, _ isComplete: Bool) throws -> T?
    ) throws -> Next<T> {
        while true {
            if let result = try body(&self, isComplete) {
                return .result(result)
            }
            if isComplete {
                return .result(nil)
            }
            precondition(!isWaiting, "AsyncBufferingSequence supports one reader at a time")
            try Task.checkCancellation()
            guard try read(from: source) else {
                isWaiting = true
                return .wait
            }
        }
    }

    mutating func endWaiting() {
        isWaiting = false
    }

    /// Reading again is worth doing more often.
    mutating func readAgainFoundBytes() {
        readAgains = readAgainsAllowed.upperBound
    }

    /// Every read again missed, so the next wait tries half as many.
    mutating func readAgainsMissed() {
        readAgains = max(readAgainsAllowed.lowerBound, readAgains / 2)
    }

    /// Reads after the bytes not yet consumed. Returns false when nothing has arrived.
    private mutating func read(from source: some AsyncByteSource) throws -> Bool {
        if consumed == bytes.count {
            bytes.removeAll(keepingCapacity: true)
        } else {
            bytes.removeFirst(consumed)
        }
        consumed = 0

        // fill the space already allocated, unless there is too little left to be worth a read
        let space = bytes.capacity - bytes.count
        var isRead = false
        let count = bytes.count
        try bytes.append(addingCapacityIfAvailable: space < size / 4 + 1 ? size : min(space, size)) { (span) throws in
            isRead = try source.read(into: &span)
        }
        isComplete = isRead && bytes.count == count
        return isRead
    }

    mutating func popFirst() -> UInt8? {
        guard consumed < bytes.count else { return nil }
        defer { consumed += 1 }
        return bytes[consumed]
    }

    mutating func popFirst(_ count: Int) -> ArraySlice<UInt8>? {
        guard consumed < bytes.count else { return nil }
        let slice = bytes[consumed...].prefix(count)
        consumed = slice.endIndex
        return slice
    }

    mutating func scan(_ body: (_ buffer: Span<UInt8>, _ isComplete: Bool) throws -> Int?, isComplete: Bool) throws -> Int? {
        let available = bytes[consumed...]
        guard let count = try body(available.span, isComplete) else { return nil }
        consumed += count
        return count
    }
}
