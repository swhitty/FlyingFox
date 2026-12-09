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

/// Decodes the same bytes through a buffering sequence, which scans the head in one pass,
/// and through the byte-at-a-time path, and expects the same requests from both.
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
        "",
    ]

    @Test(arguments: inputs, [1, 3, 4096])
    func scannedHead_MatchesLines(input: String, bufferSize: Int) async {
        let data = Data(input.utf8)
        let expected = await decodeAll(from: ConsumingAsyncSequence(data))
        let actual = await decodeAll(
            from: AsyncBufferingSequence(ConsumingAsyncSequence(data), suggestedBufferSize: bufferSize)
        )
        #expect(actual == expected)
    }

    @Test(arguments: [1, 4096])
    func invalidUTF8_Throws(bufferSize: Int) async {
        var data = Data("GET / HTTP/1.1\r\nFish: ".utf8)
        data.append(contentsOf: [0xFF, 0xFE])
        data.append(contentsOf: Data("\r\n\r\n".utf8))
        let expected = await decodeAll(from: ConsumingAsyncSequence(data))
        let actual = await decodeAll(
            from: AsyncBufferingSequence(ConsumingAsyncSequence(data), suggestedBufferSize: bufferSize)
        )
        #expect(actual == expected)
        #expect(actual.last?.hasPrefix("error") == true)
    }

    // Decodes requests until the sequence ends or decoding fails, describing each outcome.
    private func decodeAll(from bytes: some AsyncBufferedSequence<UInt8> & Sendable) async -> [String] {
        var results = [String]()
        for _ in 0..<4 {
            do {
                let request = try await HTTPDecoder.make().decodeRequest(from: bytes)
                let body = try await request.bodyData
                let headers = request.headers
                    .map { "\($0.key.rawValue.lowercased())=\($0.value)" }
                    .sorted()
                results.append(
                    "\(request.method.rawValue) \(request.path) \(request.query) \(request.version.rawValue) \(headers) \(body)"
                )
            } catch {
                results.append("error \(type(of: error)) \(error.localizedDescription)")
                break
            }
        }
        return results
    }
}
