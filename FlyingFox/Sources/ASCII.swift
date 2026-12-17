//
//  ASCII.swift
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

/// A cursor over the bytes of an HTTP message, which reads them in place without Foundation.
///
/// It borrows the bytes, so it can't outlive or be copied away from the buffer it reads.
struct ASCIIBytes: ~Copyable, ~Escapable {

    private var bytes: Span<UInt8>

    @_lifetime(copy bytes)
    init(_ bytes: Span<UInt8>) {
        self.bytes = bytes
    }

    var isEmpty: Bool { bytes.isEmpty }
    var count: Int { bytes.count }
    var first: UInt8? { bytes.isEmpty ? nil : bytes[0] }

    var isASCII: Bool {
        for index in bytes.indices where bytes[index] >= 0x80 {
            return false
        }
        return true
    }

    func contains(_ byte: UInt8) -> Bool {
        for index in bytes.indices where bytes[index] == byte {
            return true
        }
        return false
    }

    func contains(_ set: CharacterSet) -> Bool {
        for index in bytes.indices where set.contains(bytes[index]) {
            return true
        }
        return false
    }

    /// Whether the bytes are `token`, ignoring the case of A–Z. `token` must be lowercase.
    func equalsIgnoringCase(_ token: String) -> Bool {
        var index = 0
        for byte in token.utf8 {
            guard index < bytes.count, ASCII.lowercased(bytes[index]) == byte else {
                return false
            }
            index += 1
        }
        return index == bytes.count
    }

    /// Removes the first byte when it is `byte`.
    @_lifetime(self: copy self)
    mutating func read(_ byte: UInt8) -> Bool {
        guard first == byte else { return false }
        bytes = bytes.extracting(1...)
        return true
    }

    /// Removes and returns the leading bytes that are in `set`.
    @_lifetime(copy self)
    mutating func readPrefix(of set: CharacterSet) -> ASCIIBytes {
        var end = 0
        while end < bytes.count, set.contains(bytes[end]) {
            end += 1
        }
        return split(at: end, droppingSeparator: false)
    }

    /// Removes and returns the bytes up to the next line feed, which is removed too. Without a
    /// line feed, returns nil, or the remaining bytes when `allowingUnterminated` and there are any.
    @_lifetime(copy self)
    mutating func readLine(allowingUnterminated: Bool = false) -> ASCIIBytes? {
        readElement(separatedBy: .lineFeed, allowingUnterminated: allowingUnterminated)
    }

    /// Removes and returns the bytes up to the next `separator`, which is removed too, or the
    /// remaining bytes when there is none. Returns nil when no bytes remain.
    @_lifetime(copy self)
    mutating func readElement(separatedBy separator: UInt8) -> ASCIIBytes? {
        readElement(separatedBy: separator, allowingUnterminated: true)
    }

    @_lifetime(copy self)
    private mutating func readElement(separatedBy separator: UInt8, allowingUnterminated: Bool) -> ASCIIBytes? {
        var end = 0
        while end < bytes.count {
            if bytes[end] == separator {
                return split(at: end, droppingSeparator: true)
            }
            end += 1
        }
        guard allowingUnterminated, end > 0 else { return nil }
        return split(at: end, droppingSeparator: false)
    }

    @_lifetime(copy self)
    private mutating func split(at index: Int, droppingSeparator: Bool) -> ASCIIBytes {
        let prefix = bytes.extracting(0..<index)
        bytes = bytes.extracting((droppingSeparator ? index + 1 : index)...)
        return ASCIIBytes(prefix)
    }

    /// Removes the last byte when it is `byte`.
    @_lifetime(self: copy self)
    mutating func removeLast(_ byte: UInt8) {
        guard !bytes.isEmpty, bytes[bytes.count - 1] == byte else { return }
        bytes = bytes.extracting(0..<(bytes.count - 1))
    }

    /// Removes the leading bytes that are in `set`.
    @_lifetime(self: copy self)
    mutating func trimPrefix(_ set: CharacterSet) {
        var start = 0
        while start < bytes.count, set.contains(bytes[start]) {
            start += 1
        }
        bytes = bytes.extracting(start...)
    }

    /// Removes the leading and trailing bytes that are in `set`.
    @_lifetime(self: copy self)
    mutating func trim(_ set: CharacterSet) {
        trimPrefix(set)
        var end = bytes.count
        while end > 0, set.contains(bytes[end - 1]) {
            end -= 1
        }
        bytes = bytes.extracting(0..<end)
    }

    /// Decodes the bytes as UTF-8, throwing when they are not valid UTF-8.
    func makeString() throws -> String {
        let string = makeRepairedString()
        // decoding repairs invalid UTF-8 with U+FFFD, so the string's bytes then differ
        guard isASCII || bytes.withUnsafeBufferPointer({ string.utf8.elementsEqual($0) }) else {
            throw AsyncSequenceError("Invalid String Conversion")
        }
        return string
    }

    /// Decodes the bytes as UTF-8, replacing any that are invalid with U+FFFD. ASCII is never replaced.
    func makeRepairedString() -> String {
        bytes.withUnsafeBufferPointer { String(decoding: $0, as: UTF8.self) }
    }
}

extension ASCIIBytes {

    /// A set of ASCII bytes. No set contains a byte above 0x7F.
    struct CharacterSet {
        // bit n of `low` is set when the set has byte n, and bit n of `high` when it has byte 64 + n
        private var low: UInt64
        private var high: UInt64

        func contains(_ byte: UInt8) -> Bool {
            guard byte < 128 else { return false }
            return ((byte < 64 ? low : high) >> UInt64(byte & 63)) & 1 == 1
        }

        /// RFC 9110 §5.6.2 — `tchar`: a letter, a digit or one of ``!#$%&'*+-.^_`|~``.
        static var token: CharacterSet {
            CharacterSet(low: 0x03FF_6CFA_0000_0000, high: 0x57FF_FFFF_C7FF_FFFE)
        }

        /// RFC 3986 §2.3 — `unreserved`: a letter, a digit or one of `-._~`.
        static var unreserved: CharacterSet {
            CharacterSet(low: 0x03FF_6000_0000_0000, high: 0x47FF_FFFE_87FF_FFFE)
        }

        /// RFC 9110 §5.6.3 — optional whitespace (`OWS`) is space and horizontal tab.
        static var optionalWhitespace: CharacterSet {
            CharacterSet(low: 0x0000_0001_0000_0200, high: 0)
        }

        /// Space, tab, line feed, vertical tab, form feed and carriage return.
        static var whitespace: CharacterSet {
            CharacterSet(low: 0x0000_0001_0000_3E00, high: 0)
        }

        /// RFC 9110 §5.5 — the control characters a field value can't contain: every `CTL` but tab.
        static var fieldValueControl: CharacterSet {
            CharacterSet(low: 0x0000_0000_FFFF_FDFF, high: 0x8000_0000_0000_0000)
        }
    }
}

extension UInt8 {
    static var lineFeed: UInt8 { UInt8(ascii: "\n") }
    static var carriageReturn: UInt8 { UInt8(ascii: "\r") }
    static var colon: UInt8 { UInt8(ascii: ":") }
    static var comma: UInt8 { UInt8(ascii: ",") }
    static var space: UInt8 { UInt8(ascii: " ") }
    static var questionMark: UInt8 { UInt8(ascii: "?") }
}

enum ASCII {

    /// Folds A–Z to a–z, leaving every other byte as it is.
    static func lowercased(_ byte: UInt8) -> UInt8 {
        // only the letters: folding with `| 0x20` alone would also make `^` equal `~`
        (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) ? byte | 0x20 : byte
    }

    /// Folds A–Z to a–z, leaving every other character as it is.
    static func lowercased(_ string: String) -> String {
        let utf8 = string.utf8
        guard utf8.contains(where: { lowercased($0) != $0 }) else {
            return string
        }
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: utf8.count) { buffer in
            var count = 0
            for byte in utf8 {
                buffer.initializeElement(at: count, to: lowercased(byte))
                count += 1
            }
            return String(decoding: UnsafeBufferPointer(rebasing: buffer[..<count]), as: UTF8.self)
        }
    }

    /// RFC 9110 §5.6.1 — whether a comma-separated list has `token` as an element, ignoring the
    /// case of A–Z and the optional whitespace around each element. `token` must be lowercase.
    static func list(_ list: String, contains token: String) -> Bool {
        var list = list
        return list.withUTF8 { utf8 in
            var elements = ASCIIBytes(utf8.span)
            while var element = elements.readElement(separatedBy: .comma) {
                element.trim(.optionalWhitespace)
                if element.equalsIgnoringCase(token) {
                    return true
                }
            }
            return false
        }
    }
}
