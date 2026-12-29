//
//  HTTPDecoderScanHeadTests.swift
//  FlyingFox
//
//  Created by Simon Whitty on 10/12/2026.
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
@testable import FlyingSocks
import Foundation
import Testing

/// Decodes the same bytes with `decodeRequest`, which scans the head from the buffer in one pass,
/// and with a reference decoder that reads it line by line, and expects the same requests from both.
struct HTTPDecoderScanHeadTests {

    static let inputs: [String] = [
        "GET /hello?a=1 HTTP/1.1\r\nHost: localhost\r\nFish: Chips\r\n\r\n",
        "GET /hello HTTP/1.1\nHost: localhost\nFish: Chips\n\n",
        "GET /hello HTTP/1.1\r\nNoColon\r\nFish: Chips\r\nfish: Shrimp\r\n\r\n",
        "GET /hello HTTP/1.1\r\nFish: Chips\r\n",
        "GET /hello HTTP/1.1\r\nFish: Chips",
        "GET /hello HTTP/1.1",
        "\r\nGET /hello HTTP/1.1\r\n\r\n",
        "POST /fish HTTP/1.1\r\nContent-Length: 5\r\n\r\nhello",
        "GET /a HTTP/1.1\r\nA: 1\r\n\r\nGET /b HTTP/1.1\r\nB: 2\r\n\r\n",
        "POST /a HTTP/1.1\r\nContent-Length: 2\r\n\r\nhiGET /b HTTP/1.1\r\n\r\n",
        "GET /a HTTP/1.1\r\n   \r\nB: 2\r\n\r\n",
        "GET /a HTTP/1.1\r\nA : 1\r\n\r\n",
        "GET /a HTTP/1.1\r\n: 1\r\n\r\n",
        "GET /a HTTP/1.1\r\nA: 1\r2\r\n\r\n",
        "  GET   /a  HTTP/1.1 extra \t\r\nEmpty:\r\nBlank: \r\nA::b\r\nTab:\tv\t\r\n\r\n",
        "GET /a  HTTP/1.1\r\n\r\n",
        "GET  /a HTTP/1.1\r\n\r\n",
        "GET\t/a HTTP/1.1\r\n\r\n",
        "GET /a\tHTTP/1.1\r\n\r\n",
        "GET /a\r\n\r\n",
        "GET /a \r\n\r\n",
        "GET\r\n\r\n",
        "   \r\nA: 1\r\n\r\n",
        "GET\r\nA : 1\r\n\r\n",
        "get /a http/1.0\r\n\r\n",
        "GET ? HTTP/1.1\r\n\r\n",
        "GET ?a=1 HTTP/1.1\r\n\r\n",
        "GET /a? HTTP/1.1\r\n\r\n",
        "GET /a?b=1?c=2&d HTTP/1.1\r\n\r\n",
        "GET /a/../b//c/?d=%20e HTTP/1.1\r\n\r\n",
        "GET http://localhost/a/b?c=1 HTTP/1.1\r\n\r\n",
        "OPTIONS * HTTP/1.1\r\n\r\n",
        "GET /a HTTP/1.1\r\nFish: Chips\r\nfish: Shrimp, Peas\r\nFISH: Cod\r\n\r\n",
        "POST /a HTTP/1.1\r\nContent-Length: 9\r\nContent-Length: 2\r\n\r\nhi",
        "POST /a HTTP/1.1\r\nTransfer-Encoding: gzip, chunked\r\n\r\n2\r\nhi\r\n0\r\n\r\n",
        "POST /a HTTP/1.1\r\nTransfer-Encoding: chunked\r\nContent-Length: 2\r\n\r\nhi",
        "GET /café HTTP/1.1\r\nFish: Chips\u{00A0}\r\nX: Crème\r\n\r\n",
        "",
    ]

    @Test(arguments: inputs, [1, 3, 4096])
    func scannedHead_MatchesLines(input: String, bufferSize: Int) async {
        let data = Data(input.utf8)
        let expected = await decodeAll(from: ConsumingAsyncSequence(data)) {
            try await HTTPDecoder.make().decodeRequestByLines(from: $0)
        }
        let actual = await decodeAll(
            from: AsyncBufferingSequence(data, bufferSize: bufferSize)
        ) {
            try await HTTPDecoder.make().decodeRequest(from: $0)
        }
        #expect(actual == expected)
    }

    @Test(arguments: [1, 4096])
    func invalidUTF8_Throws(bufferSize: Int) async {
        var data = Data("GET / HTTP/1.1\r\nFish: ".utf8)
        data.append(contentsOf: [0xFF, 0xFE])
        data.append(contentsOf: Data("\r\n\r\n".utf8))
        let expected = await decodeAll(from: ConsumingAsyncSequence(data)) {
            try await HTTPDecoder.make().decodeRequestByLines(from: $0)
        }
        let actual = await decodeAll(
            from: AsyncBufferingSequence(data, bufferSize: bufferSize)
        ) {
            try await HTTPDecoder.make().decodeRequest(from: $0)
        }
        #expect(actual == expected)
        #expect(actual.last?.hasPrefix("error") == true)
    }

    @Test(arguments: ["\u{FF}", "\u{FF} /a HTTP/1.1", "GET /\u{FF} HTTP/1.1", "GET /?\u{FF} HTTP/1.1", "GET /a \u{FF}"])
    func requestLineWithInvalidUTF8_Throws(line: String) {
        // U+FF stands for the byte 0xFF, which is never valid in UTF-8
        let bytes = line.unicodeScalars.map { UInt8($0.value) }[...]
        #expect(throws: AsyncSequenceError.self) {
            _ = try HTTPDecoder.readRequestLine(from: ASCIIBytes(bytes.span))
        }
    }

    // Decodes requests until the sequence ends or decoding fails, describing each outcome.
    private func decodeAll<S: AsyncBufferedSequence<UInt8>>(
        from bytes: S,
        using decode: (S) async throws -> HTTPRequest
    ) async -> [String] {
        var results = [String]()
        for _ in 0..<4 {
            do {
                let request = try await decode(bytes)
                let body = try await request.bodyData
                let headers = request.headers
                    .map { "\($0.key.rawValue.lowercased())=\($0.value)" }
                    .sorted()
                results.append(
                    "\(request.method.rawValue) \(request.target.rawValue) \(request.path) \(request.query) \(request.version.rawValue) \(headers) \(body)"
                )
            } catch {
                results.append("error \(type(of: error)) \(error.localizedDescription)")
                break
            }
        }
        return results
    }
}

private extension HTTPDecoder {

    // Reads the status line and headers one line at a time, as a reference for `decodeRequest`.
    func decodeRequestByLines(from bytes: some AsyncBufferedSequence<UInt8>) async throws -> HTTPRequest {
        let status = try await bytes.collectStrings(separatedBy: "\n").takeNext()
        let headers = try await bytes
            .collectStrings(separatedBy: "\n")
            .prefix { $0 != "\r" && $0 != "" }
            .map { try Self.readHeader(from: Array($0.utf8)[...]) }
            .reduce(into: [HTTPHeader: String]()) { $0[$1.header] = $1.value }
        let comps = status
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard comps.count == 3 else {
            throw Error("No HTTP Method")
        }
        let body = try await readBody(
            from: bytes,
            contentLength: headers[.contentLength],
            transferEncoding: headers[.transferEncoding]
        )
        return HTTPRequest(
            method: HTTPMethod(String(comps[0])),
            version: HTTPVersion(String(comps[2])),
            target: makeTarget(from: comps[1]),
            headers: HTTPHeaders(headers),
            body: body
        )
    }
}
