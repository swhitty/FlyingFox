//
//  HTTPDecoderHeaderTests.swift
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

@testable import FlyingFox
import FlyingSocks
import Foundation
import Testing

struct HTTPDecoderHeaderTests {

    // RFC 9110 §5.6.2 — tchar
    @Test
    func tokenCharacters() {
        let tchars = Set("!#$%&'*+-.^_`|~0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ".utf8)
        for byte in UInt8.min...UInt8.max {
            #expect(ASCIIBytes.CharacterSet.token.contains(byte) == tchars.contains(byte), "\(byte)")
        }
    }

    // RFC 3986 §2.3 — unreserved
    @Test
    func unreservedCharacters() {
        let unreserved = Set("-._~0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ".utf8)
        for byte in UInt8.min...UInt8.max {
            #expect(ASCIIBytes.CharacterSet.unreserved.contains(byte) == unreserved.contains(byte), "\(byte)")
        }
    }

    @Test
    func whitespaceCharacters() {
        for byte in UInt8.min...UInt8.max {
            // RFC 9110 §5.6.3 — OWS
            #expect(ASCIIBytes.CharacterSet.optionalWhitespace.contains(byte) == [0x09, 0x20].contains(byte), "\(byte)")
            #expect(ASCIIBytes.CharacterSet.whitespace.contains(byte) == [0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20].contains(byte), "\(byte)")
        }
    }

    // RFC 9110 §5.5 — every CTL but tab
    @Test
    func fieldValueControlCharacters() {
        for byte in UInt8.min...UInt8.max {
            let isControl = (byte < 0x20 && byte != 0x09) || byte == 0x7F
            #expect(ASCIIBytes.CharacterSet.fieldValueControl.contains(byte) == isControl, "\(byte)")
        }
    }

    // ASCIIBytes can't be copied or escape, so each test reads plain values out of it before
    // handing them to #expect.
    @Test(arguments: [
        (" \t a b\t ", "a b"), ("a", "a"), (" \t ", ""), ("", ""), ("\ra\r", "\ra\r")
    ])
    func bytes_TrimOptionalWhitespace(input: String, expected: String) throws {
        let array = Array(input.utf8)[...]
        var bytes = ASCIIBytes(array.span)
        bytes.trim(.optionalWhitespace)
        let string = try bytes.makeString()
        #expect(string == expected)
    }

    @Test
    func bytes_TrimWhitespace() throws {
        let array = Array("\r\n\u{B}\u{C} a\tb\r".utf8)[...]
        var bytes = ASCIIBytes(array.span)
        bytes.trim(.whitespace)
        let string = try bytes.makeString()
        #expect(string == "a\tb")
    }

    @Test
    func bytes_ReadPrefix() throws {
        let array = Array("Fish: Chips".utf8)[...]
        var bytes = ASCIIBytes(array.span)
        let name = try bytes.readPrefix(of: .token).makeString()
        let first = bytes.first
        let readComma = bytes.read(.comma)
        let readColon = bytes.read(.colon)
        let count = bytes.count
        let isNextPrefixEmpty = bytes.readPrefix(of: .token).isEmpty
        let contains = (
            letter: bytes.contains(UInt8(ascii: "C")),
            colon: bytes.contains(.colon),
            whitespace: bytes.contains(.optionalWhitespace),
            control: bytes.contains(.fieldValueControl)
        )
        #expect(name == "Fish")
        #expect(first == UInt8(ascii: ":"))
        #expect(!readComma)
        #expect(readColon)
        #expect(count == 6)
        #expect(isNextPrefixEmpty)
        #expect(contains == (letter: true, colon: false, whitespace: true, control: false))
    }

    @Test
    func bytes_ReadLines() throws {
        let array = Array("a\r\n\nb".utf8)[...]
        var bytes = ASCIIBytes(array.span)
        var lines = [String]()
        while let line = bytes.readLine() {
            lines.append(try line.makeString())
        }
        let remaining = bytes.count
        #expect(lines == ["a\r", ""])
        #expect(remaining == 1)

        while let line = bytes.readLine(allowingUnterminated: true) {
            lines.append(try line.makeString())
        }
        let isEmpty = bytes.isEmpty
        #expect(lines == ["a\r", "", "b"])
        #expect(isEmpty)
    }

    @Test(arguments: [
        ("a,b", ["a", "b"]), ("a", ["a"]), ("", []), (",", [""]), ("a,", ["a"]), (",a,,b", ["", "a", "", "b"])
    ])
    func bytes_ReadElements(input: String, expected: [String]) throws {
        let array = Array(input.utf8)[...]
        var bytes = ASCIIBytes(array.span)
        var elements = [String]()
        while let element = bytes.readElement(separatedBy: .comma) {
            elements.append(try element.makeString())
        }
        #expect(elements == expected)
    }

    @Test
    func bytes_RemoveLast() throws {
        let array = Array("a\r\r".utf8)[...]
        var bytes = ASCIIBytes(array.span)
        bytes.removeLast(.carriageReturn)
        let countAfterCarriageReturn = bytes.count
        bytes.removeLast(.lineFeed)
        let countAfterLineFeed = bytes.count
        #expect(countAfterCarriageReturn == 2)
        #expect(countAfterLineFeed == 2)

        let none = array[..<0]
        var empty = ASCIIBytes(none.span)
        empty.removeLast(.carriageReturn)
        let isEmpty = empty.isEmpty
        let first = empty.first
        #expect(isEmpty)
        #expect(first == nil)
    }

    @Test(arguments: [
        ("keep-alive", true), ("keep-aliv", false), ("keep-alive2", false), ("", false)
    ])
    func bytes_EqualsIgnoringCase(token: String, expected: Bool) {
        let array = Array("Keep-Alive".utf8)[...]
        let isEqual = ASCIIBytes(array.span).equalsIgnoringCase(token)
        #expect(isEqual == expected)
    }

    @Test
    func bytes_MakeString() throws {
        let valid = Array("Crème".utf8)[...]
        let string = try ASCIIBytes(valid.span).makeString()
        let isASCII = ASCIIBytes(valid.span).isASCII
        #expect(string == "Crème")
        #expect(!isASCII)

        let invalid: ArraySlice<UInt8> = [0x61, 0xFF]
        let repaired = ASCIIBytes(invalid.span).makeRepairedString()
        #expect(repaired == "a\u{FFFD}")
        #expect(throws: AsyncSequenceError.self) {
            _ = try ASCIIBytes(invalid.span).makeString()
        }
    }

    @Test(arguments: [
        ("Fish: Chips", "Fish", "Chips"),
        ("Fish: Chips\r", "Fish", "Chips"),
        ("fish:chips", "fish", "chips"),
        ("Fish: \t Chips \t \r", "Fish", "Chips"),
        ("Fish:", "Fish", ""),
        ("Fish: \r", "Fish", ""),
        ("Fish: a:b", "Fish", "a:b"),
        ("Fish::b", "Fish", ":b"),
        ("!#$%&'*+-.^_`|~09azAZ: ok", "!#$%&'*+-.^_`|~09azAZ", "ok"),
        ("Fish: Crème Brûlée", "Fish", "Crème Brûlée"),
        ("Fish: \u{00A0}Chips\u{00A0}", "Fish", "\u{00A0}Chips\u{00A0}")
    ])
    func validHeader_IsRead(line: String, name: String, value: String) throws {
        let header = try HTTPDecoder.make().readHeader(from: line)
        #expect(header.header.rawValue == name)
        #expect(header.value == value)
    }

    // RFC 9110 §5.5 — a tab is allowed within a field value
    @Test
    func tabInsideValue_IsKept() throws {
        let header = try HTTPDecoder.make().readHeader(from: "Fish: Fried\tChips\t\r")
        #expect(header.value == "Fried\tChips")
    }

    // RFC 9110 §5.6.2 — a field name has at least one tchar
    @Test
    func emptyName_Throws() {
        let error = #expect(throws: HTTPDecoder.Error.self) {
            try HTTPDecoder.make().readHeader(from: ": Chips\r")
        }
        #expect(error?.errorDescription == "Invalid Header: empty name")
    }

    // RFC 9112 §5.1 — no whitespace is allowed between the field name and colon
    @Test(arguments: ["Fish : Chips\r", "Fish\t: Chips\r", "Fish \t : Chips\r"])
    func whitespaceBeforeColon_Throws(line: String) {
        let error = #expect(throws: HTTPDecoder.Error.self) {
            try HTTPDecoder.make().readHeader(from: line)
        }
        #expect(error?.errorDescription == "Invalid Header: whitespace before colon")
    }

    @Test(arguments: ["Fish\r", "Fish Chips\r", "   \r", "\t"])
    func missingColon_Throws(line: String) {
        let error = #expect(throws: HTTPDecoder.Error.self) {
            try HTTPDecoder.make().readHeader(from: line)
        }
        #expect(error?.errorDescription == "Invalid Header: missing colon")
    }

    // RFC 9110 §5.6.2 — a field name is made of tchar only
    @Test(arguments: [
        " Fish: Chips\r",
        "\tFish: Chips\r",
        " : Chips\r",
        "Fried Fish: Chips\r",
        "Fish(1): Chips\r",
        "Fish\"@\": Chips\r",
        "Fish\r: Chips\r",
        "Fish\u{0}: Chips\r",
        "Fish\u{7F}: Chips\r",
        "Café: Crème\r"
    ])
    func invalidName_Throws(line: String) {
        let error = #expect(throws: HTTPDecoder.Error.self) {
            try HTTPDecoder.make().readHeader(from: line)
        }
        #expect(error?.errorDescription == "Invalid Header: invalid name")
    }

    // RFC 9110 §5.5 — CR within a field value must be rejected or replaced
    @Test(arguments: ["Fish: Fried\rChips\r", "Fish: Chips\r\r", "Fish:\rChips"])
    func carriageReturnInValue_Throws(line: String) {
        let error = #expect(throws: HTTPDecoder.Error.self) {
            try HTTPDecoder.make().readHeader(from: line)
        }
        #expect(error?.errorDescription == "Invalid Header: control character in value")
    }

    // RFC 9110 §5.5 — NUL within a field value must be rejected or replaced
    @Test
    func nulInValue_Throws() {
        let error = #expect(throws: HTTPDecoder.Error.self) {
            try HTTPDecoder.make().readHeader(from: "Fish: Fried\u{0}Chips\r")
        }
        #expect(error?.errorDescription == "Invalid Header: control character in value")
    }

    // RFC 9110 §5.5 — field values contain no control characters but tab
    @Test(arguments: [UInt8(0x01), 0x08, 0x0B, 0x0C, 0x1B, 0x1F])
    func controlCharacterInValue_Throws(byte: UInt8) {
        let line = Array("Fish: Fried".utf8) + [byte] + Array("Chips\r".utf8)
        let error = #expect(throws: HTTPDecoder.Error.self) {
            try HTTPDecoder.readHeader(from: line[...])
        }
        #expect(error?.errorDescription == "Invalid Header: control character in value")
    }

    // RFC 9110 §5.5 — DEL is not a field value character
    @Test
    func deleteInValue_Throws() {
        let error = #expect(throws: HTTPDecoder.Error.self) {
            try HTTPDecoder.make().readHeader(from: "Fish: Fried\u{7F}Chips\r")
        }
        #expect(error?.errorDescription == "Invalid Header: control character in value")
    }

    // RFC 9110 §5.5 — obs-text is allowed, but is only decoded when it is UTF-8
    @Test
    func invalidUTF8InValue_Throws() {
        let truncated: [[UInt8]] = [[0xE2, 0x82], [0xF0, 0x9F, 0x98], [0xFF]]
        for bytes in truncated {
            let line = Array("Fish: ".utf8) + bytes + Array("\r".utf8)
            #expect(throws: AsyncSequenceError.self) {
                try HTTPDecoder.readHeader(from: line[...])
            }
        }
    }

    @Test
    func replacementCharacterInValue_IsRead() throws {
        let header = try HTTPDecoder.make().readHeader(from: "Fish: \u{FFFD}\r")
        #expect(header.value == "\u{FFFD}")
    }

    @Test(arguments: [
        "GET /hello HTTP/1.1\r\nFish : Chips\r\n\r\n",
        "GET /hello HTTP/1.1\r\n: Chips\r\n\r\n",
        "GET /hello HTTP/1.1\r\nFish\r\n\r\n",
        "GET /hello HTTP/1.1\r\nFried Fish: Chips\r\n\r\n",
        "GET /hello HTTP/1.1\r\nFish: Chips\r\n Folded: Line\r\n\r\n",
        "GET /hello HTTP/1.1\r\nFish: Fried\rChips\r\n\r\n",
        "GET /hello HTTP/1.1\r\nFish: Fried\u{0}Chips\r\n\r\n"
    ])
    func request_Throws_WhenHeaderIsInvalid(input: String) async {
        await #expect(throws: HTTPDecoder.Error.self) {
            try await HTTPDecoder.make().decodeRequest(
                from: AsyncBufferingSequence(Data(input.utf8))
            )
        }
    }

    @Test
    func response_Throws_WhenHeaderIsInvalid() async {
        await #expect(throws: HTTPDecoder.Error.self) {
            try await HTTPDecoder.make().decodeResponse(
                from: ConsumingAsyncSequence(Data("HTTP/1.1 200 OK\r\nFish : Chips\r\n\r\n".utf8))
            )
        }
    }

    @Test
    func statusLine_IsTrimmed() async throws {
        let request = try await HTTPDecoder.make().decodeRequest(
            from: AsyncBufferingSequence(Data(" \t GET /a HTTP/1.1 \t\r\nFish:\tChips\t\r\n\r\n".utf8))
        )
        #expect(request.method == .GET)
        #expect(request.path == "/a")
        #expect(request.version == HTTPVersion("HTTP/1.1"))
        #expect(request.headers[HTTPHeader("Fish")] == "Chips")
    }
}
