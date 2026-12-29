//
//  HTTPDecoderTests.swift
//  FlyingFox
//
//  Created by Simon Whitty on 17/02/2022.
//  Copyright © 2022 Simon Whitty. All rights reserved.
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

struct HTTPDecoderTests {

    @Test
    func GETMethod_IsParsed() async throws {
        let request = try await HTTPDecoder.make().decodeRequestFromString(
            """
            GET /hello HTTP/1.1\r
            \r
            """
        )

        #expect(
            request.method == .GET
        )
    }

    @Test
    func POSTMethod_IsParsed() async throws {
        let request = try await HTTPDecoder.make().decodeRequestFromString(
            """
            POST /hello HTTP/1.1\r
            \r
            """
        )

        #expect(
            request.method == .POST
        )
    }

    @Test
    func CUSTOMMethod_IsParsed() async throws {
        let request = try await HTTPDecoder.make().decodeRequestFromString(
            """
            FISH /hello HTTP/1.1\r
            \r
            """
        )

        #expect(
            request.method == HTTPMethod("FISH")
        )
    }

    @Test
    func path_IsParsed() async throws {
        let request = try await HTTPDecoder.make().decodeRequestFromString(
            """
            GET /hello/world?fish=Chips&with=Mushy%20Peas HTTP/1.1\r
            \r
            """
        )

        #expect(
            request.path == "/hello/world"
        )

        #expect(
            request.query == [
                .init(name: "fish", value: "Chips"),
                .init(name: "with", value: "Mushy Peas")
            ]
        )
    }

    @Test
    func naughtyPath_IsParsed() async throws {
        let request = try await HTTPDecoder.make().decodeRequestFromString(
            """
            GET /../a/b/../c/./d.html?fish=Chips&with=Mushy%20Peas HTTP/1.1\r
            \r
            """
        )

        #expect(
            request.path == "/a/c/d.html"
        )

        #expect(
            request.query == [
                .init(name: "fish", value: "Chips"),
                .init(name: "with", value: "Mushy Peas")
            ]
        )
    }

    @Test
    func headers_AreParsed() async throws {
        let request = try await HTTPDecoder.make().decodeRequestFromString(
            """
            GET /hello HTTP/1.1\r
            Fish: Chips\r
            Connection: Keep-Alive\r
            content-type: none\r
            \r
            """
        )

        #expect(
            request.headers == [
                HTTPHeader("Fish"): "Chips",
                HTTPHeader("Connection"): "Keep-Alive",
                HTTPHeader("Content-Type"): "none"
            ]
        )
    }

    @Test
    func repeatedResponseHeaders_KeepEveryValue_InOrder() async throws {
        let response = try await HTTPDecoder.make().decodeResponseFromString(
            """
            HTTP/1.1 200 OK\r
            Set-Cookie: a=1\r
            Content-Length: 5\r
            set-cookie: b=2; Expires=Wed, 21 Oct 2026 07:28:00 GMT\r
            \r
            Hello
            """
        )

        #expect(
            response.headers.values(for: .setCookie) == ["a=1", "b=2; Expires=Wed, 21 Oct 2026 07:28:00 GMT"]
        )
        #expect(try await response.bodyString == "Hello")
    }

    @Test
    func body_IsNotParsed_WhenContentLength_IsNotProvided() async throws {
        let request = try await HTTPDecoder.make().decodeRequestFromString(
            """
            GET /hello HTTP/1.1\r
            \r
            Hello
            """
        )

        #expect(
            try await request.bodyData == Data()
        )
    }

    @Test
    func body_IsParsed_WhenContentLength_IsProvided() async throws {
        let request = try await HTTPDecoder.make().decodeRequestFromString(
            """
            GET /hello HTTP/1.1\r
            Content-Length: 5\r
            \r
            Hello
            """
        )

        #expect(
            try await request.bodyString == "Hello"
        )
    }

    @Test
    func invalidStatusLine_ThrowsError() async {
        await #expect(throws: HTTPDecoder.Error.self) {
            try await HTTPDecoder.make().decodeRequestFromString(
                """
                GET/hello HTTP/1.1\r
                \r
                """
            )
        }
    }

    @Test
    func body_ThrowsError_WhenSequenceEnds() async throws {
        await #expect(throws: SocketError.self) {
            try await HTTPDecoder.make(sharedRequestReplaySize: 1024).readBody(from: AsyncBufferedEmptySequence(completeImmediately: true), contentLength: "100", transferEncoding: nil).get()
        }
        await #expect(throws: SocketError.self) {
            try await HTTPDecoder.make(sharedRequestBufferSize: 1024).readBody(from: AsyncBufferedEmptySequence(completeImmediately: true), contentLength: "100", transferEncoding: nil).get()
        }
    }

    @Test
    func bodySequence_CanReplay_WhenSizeIsLessThanMax() async throws {
        let decoder = HTTPDecoder.make(sharedRequestBufferSize: 1, sharedRequestReplaySize: 100)
        let sequence = try await decoder.readBodyFromString("Fish & Chips")
        #expect(sequence.count == 12)
        #expect(sequence.canReplay)
    }

    @Test
    func bodySequence_CanNotReplay_WhenSizeIsGreaterThanMax() async throws {
        let decoder = HTTPDecoder.make(sharedRequestBufferSize: 1, sharedRequestReplaySize: 2)
        let sequence = try await decoder.readBodyFromString("Fish & Chips")
        #expect(sequence.count == 12)
        #expect(!sequence.canReplay)
    }

    @Test
    func invalidPathDecodes() {
        let comps = HTTPDecoder.make().readComponents(from: "")
        #expect(comps.path == "")
        #expect(comps.query == [])
    }

    @Test
    func percentEncodedPathDecodes() {
        #expect(
            HTTPDecoder.make().readComponents(from: "/fish%20chips").path == "/fish chips"
        )
        #expect(
            HTTPDecoder.make().readComponents(from: "/ocean/fish%20and%20chips").path == "/ocean/fish and chips"
        )
    }

    @Test
    func percentQueryStringDecodes() {
        #expect(
            HTTPDecoder.make().readComponents(from: "/?fish=%F0%9F%90%9F").query == [
                .init(name: "fish", value: "🐟")
            ]
        )
        #expect(
            HTTPDecoder.make().readComponents(from: "?%F0%9F%90%A1=chips").query == [
                .init(name: "🐡", value: "chips")
            ]
        )
    }

    @Test
    func emptyQueryItem_Decodes() {
        #expect(
            HTTPDecoder.make().readComponents(from: "/?name=").query == [
                .init(name: "name", value: "")
            ]
        )
    }

    @Test
    func responseInvalidStatusLine_ThrowsErrorM() async throws {
        await #expect(throws: HTTPDecoder.Error.self) {
            try await HTTPDecoder.make().decodeRequestFromString(
                """
                HTTP/1.1\r
                \r
                """
            )
        }
    }

    @Test
    func responseBody_IsNotParsed_WhenContentLength_IsNotProvided() async throws {
        let response = try await HTTPDecoder.make().decodeResponseFromString(
            """
            HTTP/1.1 202 OK \r
            \r
            Hello
            """
        )

        #expect(
            try await response.bodyData == Data()
        )
    }

    @Test
    func responseBody_IsParsed_WhenContentLength_IsProvided() async throws {
        let response = try await HTTPDecoder.make().decodeResponseFromString(
            """
            HTTP/1.1 202 OK \r
            Content-Length: 5\r
            \r
            Hello
            """
        )

        #expect(
            try await response.bodyString == "Hello"
        )
    }

    @Test
    func standardizedPath() {
        #expect(
            HTTPDecoder.standardizePath("/../a/b/../c/./d.html") == "/a/c/d.html"
        )
        #expect(
            HTTPDecoder.standardizePath("/../a/b/../c/./d.html", fallback: true) == "/a/c/d.html"
        )
    }

    // Every path that skips standardizing must be one that standardizing leaves as it is.
    @Test
    func standardizedPaths_AreUnchanged() {
        var paths = [""]
        var last = paths
        for _ in 0..<6 {
            last = last.flatMap { path in ["/", ".", "a", "-"].map { path + $0 } }
            paths += last
        }
        paths += ["/~fish_and-chips.html", "/0/Z/z/9", "/fish%20", "/a:b", "/a;b", "/é", "/a b"]

        var count = 0
        for path in paths where HTTPDecoder.isStandardizedPath(path) {
            let expected = HTTPDecoder.make().makeComponents(from: URLComponents(string: path))
            #expect(expected.path == path)
            #expect(expected.query == [])
            count += 1
        }
        #expect(count > 100)
    }

    @Test(arguments: ["/", "/user", "/user/0", "/fish.html", "/a..b/c.", "/~a_b-c"])
    func standardizedPath_IsDetected(path: String) {
        #expect(HTTPDecoder.isStandardizedPath(path))
    }

    @Test(arguments: ["", "a", "//", "//a", "/a/", "/a//b", "/.", "/..", "/a/../b", "/.a", "/a%2e", "/a?b", "*", "http://a/b", "/é"])
    func unstandardizedPath_IsDetected(path: String) {
        #expect(!HTTPDecoder.isStandardizedPath(path))
    }

    // RFC 3986 §5.2.4 — dot segments are removed, including percent-encoded ones.
    @Test(arguments: [
        ("/a/%2e%2e/b", "/b"),
        ("/a/%2E%2E/b", "/b"),
        ("/a/.%2e/b", "/b"),
        ("/a/..%2Fb", "/b"),
        ("/a/%2e%2e%2fb", "/b"),
        ("/a/b%2f..%2f..%2fc", "/c"),
        ("/a/%2e/b", "/a/b"),
        ("/a/%2e%2e", "/"),
        ("/%2e%2e/%2e%2e/etc/hosts", "/etc/hosts"),
        ("/a/%2e%2e/%2e%2e/%2e%2e/b", "/b"),
        ("/fish%20chips/.%2e/peas", "/peas"),
        ("/a/%2e%2eb/c", "/a/..b/c"),
        ("/a/b%2e%2e/c", "/a/b../c"),
        ("/a/%2e%2e%2e/c", "/a/.../c"),
        ("/fish%20chips/peas", "/fish chips/peas")
    ])
    func standardizedPath_RemovesEncodedDotSegments(path: String, expected: String) {
        #expect(
            HTTPDecoder.standardizePath(path) == expected
        )
        #expect(
            HTTPDecoder.standardizePath(path, fallback: true) == expected
        )
    }

    @Test
    func removingDecodedDotSegments() {
        #expect(HTTPDecoder.removingDecodedDotSegments("") == "")
        #expect(HTTPDecoder.removingDecodedDotSegments("/") == "/")
        #expect(HTTPDecoder.removingDecodedDotSegments("/..") == "/")
        #expect(HTTPDecoder.removingDecodedDotSegments("/a/b/../../..") == "/")
        #expect(HTTPDecoder.removingDecodedDotSegments("../../a") == "a")
        #expect(HTTPDecoder.removingDecodedDotSegments("a/./b/../c") == "a/c")
        #expect(HTTPDecoder.removingDecodedDotSegments("/a/../\u{301}b") == "/\u{301}b")
    }

    @Test
    func request_RemovesEncodedDotSegments_FromPath() async throws {
        let request = try await HTTPDecoder.make().decodeRequestFromString(
            """
            GET /server/path/%2e%2e/%2e%2e/etc/hosts?fish=chips HTTP/1.1\r
            \r

            """
        )

        #expect(request.path == "/etc/hosts")
        #expect(request.query == [.init(name: "fish", value: "chips")])
    }

    // RFC 9112 §7.1 — chunked-coded request bodies are decoded into the body data.
    @Test
    func body_IsParsed_WhenTransferEncoding_IsChunked() async throws {
        let request = try await HTTPDecoder.make().decodeRequestFromString(
            """
            POST /hello HTTP/1.1\r
            Transfer-Encoding: chunked\r
            \r
            5\r
            Hello\r
            7\r
             World!\r
            0\r
            \r

            """
        )

        #expect(try await request.bodyString == "Hello World!")
    }

    @Test
    func body_IsEmpty_WhenChunkedTerminatorOnly() async throws {
        let request = try await HTTPDecoder.make().decodeRequestFromString(
            """
            POST /hello HTTP/1.1\r
            Transfer-Encoding: chunked\r
            \r
            0\r
            \r

            """
        )

        #expect(try await request.bodyData == Data())
    }

    // RFC 9112 §7.1.2 — trailer fields are consumed but not part of the body.
    @Test
    func chunkedBody_IgnoresTrailerHeaders() async throws {
        let request = try await HTTPDecoder.make().decodeRequestFromString(
            """
            POST /hello HTTP/1.1\r
            Transfer-Encoding: chunked\r
            \r
            5\r
            Hello\r
            0\r
            X-Trailer: ignored\r
            \r

            """
        )

        #expect(try await request.bodyString == "Hello")
    }

    // RFC 9112 §6.1 — reject simultaneous Content-Length and Transfer-Encoding (smuggling prevention).
    @Test
    func contentLengthAndTransferEncoding_ThrowsError() async throws {
        await #expect(throws: HTTPDecoder.Error.self) {
            try await HTTPDecoder.make().decodeRequestFromString(
                """
                POST /hello HTTP/1.1\r
                Content-Length: 5\r
                Transfer-Encoding: chunked\r
                \r
                Hello
                """
            )
        }
    }

    // RFC 9112 §6.3 #5 — invalid Content-Length is an unrecoverable framing error.
    @Test
    func nonNumericContentLength_ThrowsError() async throws {
        await #expect(throws: HTTPDecoder.Error.self) {
            try await HTTPDecoder.make().decodeRequestFromString(
                """
                POST /hello HTTP/1.1\r
                Content-Length: abc\r
                \r
                """
            )
        }
    }

    @Test
    func negativeContentLength_ThrowsError() async throws {
        await #expect(throws: HTTPDecoder.Error.self) {
            try await HTTPDecoder.make().decodeRequestFromString(
                """
                POST /hello HTTP/1.1\r
                Content-Length: -5\r
                \r
                """
            )
        }
    }

    // RFC 9112 §6.3 #5 — Content-Length values that differ are an unrecoverable framing error.
    @Test(arguments: [("5", "2"), ("2", "5"), ("5", "abc"), ("abc", "5"), ("5", "")])
    func differentResponseContentLengths_ThrowError(first: String, second: String) async {
        let head = "Content-Length: \(first)\r\ncontent-length: \(second)\r\n\r\nHello"
        await #expect(throws: HTTPDecoder.Error.self) {
            try await HTTPDecoder.make().decodeResponseFromString("HTTP/1.1 200 OK\r\n" + head)
        }
    }

    // RFC 9110 §8.6 — a Content-Length repeated with the same value is replaced with a single one.
    @Test
    func sameResponseContentLengths_AreReadAsOne() async throws {
        let head = "Content-Length: 5\r\nContent-Length: 5\r\n\r\nHello"
        let response = try await HTTPDecoder.make().decodeResponseFromString("HTTP/1.1 200 OK\r\n" + head)
        #expect(response.headers.values(for: .contentLength) == ["5"])
        #expect(try await response.bodyString == "Hello")
    }

    // RFC 9112 §7.1 — `chunk-ext` (preceded by `;`) is permitted on the chunk-size line.
    @Test
    func chunkExt_IsIgnored() async throws {
        let request = try await HTTPDecoder.make().decodeRequestFromString(
            """
            POST /hello HTTP/1.1\r
            Transfer-Encoding: chunked\r
            \r
            5;name=value\r
            Hello\r
            0\r
            \r

            """
        )

        #expect(try await request.bodyString == "Hello")
    }

    @Test
    func invalidChunkSize_ThrowsError() async throws {
        let request = try await HTTPDecoder.make().decodeRequestFromString(
            """
            POST /hello HTTP/1.1\r
            Transfer-Encoding: chunked\r
            \r
            XX\r
            \r

            """
        )

        await #expect(throws: HTTPDecoder.Error.self) {
            _ = try await request.bodyData
        }
    }

    @Test
    func missingCRLFAfterChunkData_ThrowsError() async throws {
        let request = try await HTTPDecoder.make().decodeRequestFromString(
            """
            POST /hello HTTP/1.1\r
            Transfer-Encoding: chunked\r
            \r
            5\r
            HelloAB
            """
        )

        await #expect(throws: HTTPDecoder.Error.self) {
            _ = try await request.bodyData
        }
    }

    // Truncated chunked-body: chunk-size line never terminates → SocketError.disconnected.
    @Test
    func truncatedChunkSize_ThrowsError() async throws {
        let request = try await HTTPDecoder.make().decodeRequestFromString(
            """
            POST /hello HTTP/1.1\r
            Transfer-Encoding: chunked\r
            \r
            5
            """
        )

        await #expect(throws: SocketError.self) {
            _ = try await request.bodyData
        }
    }

    // Truncated chunked-body: stream ends inside chunk-data → SocketError.disconnected.
    @Test
    func truncatedChunkData_ThrowsError() async throws {
        let request = try await HTTPDecoder.make().decodeRequestFromString(
            """
            POST /hello HTTP/1.1\r
            Transfer-Encoding: chunked\r
            \r
            5\r
            Hi
            """
        )

        await #expect(throws: SocketError.self) {
            _ = try await request.bodyData
        }
    }

    // RFC 9112 §6.1 — only `chunked` transfer coding is supported here.
    @Test
    func unsupportedTransferEncoding_ThrowsError() async throws {
        await #expect(throws: HTTPDecoder.Error.self) {
            try await HTTPDecoder.make().decodeRequestFromString(
                """
                POST /hello HTTP/1.1\r
                Transfer-Encoding: gzip\r
                \r
                """
            )
        }
    }
}

private extension HTTPDecoder {

    func decodeRequestFromString(_ string: String) async throws -> HTTPRequest {
        try await decodeRequest(from: AsyncBufferingSequence(string.data(using: .utf8)!))
    }

    func decodeResponseFromString(_ string: String) async throws -> HTTPResponse {
        try await decodeResponse(from: ConsumingAsyncSequence(string.data(using: .utf8)!))
    }

    func readBodyFromString(_ string: String) async throws -> HTTPBodySequence {
        let data = string.data(using: .utf8)!
        return try await readBody(
            from: ConsumingAsyncSequence(data),
            contentLength: "\(data.count)",
            transferEncoding: nil
        )
    }
}
