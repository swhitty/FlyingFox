//
//  HTTPHeadersTests.swift
//  FlyingFox
//
//  Created by Simon Whitty on 11/07/2024.
//  Copyright © 2024 Simon Whitty. All rights reserved.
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
import Foundation
import Testing

struct HTTPHeadersTests {

    @Test
    func stringValue() {
        // given
        var headers = HTTPHeaders()
        headers[.transferEncoding] = "Identity"

        #expect(
            headers[.transferEncoding] == "Identity"
        )

        #expect(
            headers.values(for: .transferEncoding) == ["Identity"]
        )

        #expect(
            headers.values(for: .contentType) == []
        )
    
        headers.addValue("chunked", for: .transferEncoding)

        #expect(
            headers[.transferEncoding] == "Identity, chunked"
        )

        #expect(
            headers.values(for: .transferEncoding) == ["Identity", "chunked"]
        )
    }

    @Test
    func values() {
        var headers = HTTPHeaders()
        headers.addValue("Fish", for: .setCookie)
        headers.addValue("Chips", for: .setCookie)

        #expect(headers[.setCookie] == "Fish")
        #expect(headers.values(for: .setCookie) == ["Fish", "Chips"])
    }

    // the commas are part of the URL and the filename, so they don't separate values
    @Test
    func dictionaryLiteral_KeepsCommas() {
        let headers: HTTPHeaders = [
            .location: "https://fish.com/map?ll=51.5,-0.1",
            .contentDisposition: #"attachment; filename="fish,chips.txt""#
        ]

        #expect(headers[.location] == "https://fish.com/map?ll=51.5,-0.1")
        #expect(headers[.contentDisposition] == #"attachment; filename="fish,chips.txt""#)
    }

    // RFC 9110 §5.1 — field names are case-insensitive
    @Test
    func names_CompareIgnoringASCIICase() {
        #expect(HTTPHeader("Content-Type") == HTTPHeader("content-type"))
        #expect(HTTPHeader("Content-Type") == HTTPHeader("CONTENT-TYPE"))
        #expect(HTTPHeader("Content-Type").hashValue == HTTPHeader("cONTENT-tYPE").hashValue)
        #expect(HTTPHeader("Content-Type") != HTTPHeader("Content-Typf"))
        #expect(HTTPHeader("Content-Type") != HTTPHeader("Content-Type "))
        #expect(HTTPHeader("") == HTTPHeader(""))

        var headers = [HTTPHeader: String]()
        headers[HTTPHeader("Sec-WebSocket-Version")] = "13"
        #expect(headers[HTTPHeader("sec-websocket-version")] == "13")
        #expect(headers[.webSocketVersion] == "13")
    }

    @Test
    func names_FoldOnlyLetters() {
        // each pair differs only by the bit that separates A–Z from a–z
        #expect(HTTPHeader("^") != HTTPHeader("~"))
        #expect(HTTPHeader("@") != HTTPHeader("`"))
        #expect(HTTPHeader("[") != HTTPHeader("{"))
        #expect(HTTPHeader("_") != HTTPHeader("\u{7F}"))
        #expect(HTTPHeader("a^") != HTTPHeader("A~"))
        #expect(HTTPHeader("X-Café") == HTTPHeader("x-café"))
        #expect(HTTPHeader("X-Café") != HTTPHeader("X-CAFÉ"))
        #expect(HTTPHeader("Kelvin") != HTTPHeader("\u{212A}elvin"))
    }

    @Test
    func rawValue_IsKeptAsWritten() {
        var header = HTTPHeader("Content-Type")
        #expect(header.rawValue == "Content-Type")
        #expect(HTTPHeader(rawValue: "X-FISH").rawValue == "X-FISH")

        header.rawValue = "ETag"
        #expect(header.rawValue == "ETag")
        #expect(header == HTTPHeader("etag"))
        #expect(header.hashValue == HTTPHeader("ETAG").hashValue)
        #expect(header != HTTPHeader("content-type"))
    }

    @Test
    func lowercased_FoldsOnlyASCIILetters() {
        #expect(ASCII.lowercased("") == "")
        #expect(ASCII.lowercased("fish") == "fish")
        #expect(ASCII.lowercased("Fish-AND-Chips-09") == "fish-and-chips-09")
        #expect(ASCII.lowercased("@[\\]^_`{|}~") == "@[\\]^_`{|}~")
        #expect(ASCII.lowercased("CAFÉ Ünïcode") == "cafÉ Ünïcode")
        for byte in UInt8.min...UInt8.max {
            let isUpper = (0x41...0x5A).contains(byte)
            #expect(ASCII.lowercased(byte) == (isUpper ? byte + 0x20 : byte))
        }
    }
}
