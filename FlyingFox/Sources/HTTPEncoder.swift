//
//  HTTPEncoder.swift
//  FlyingFox
//
//  Created by Simon Whitty on 13/02/2022.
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

import FlyingSocks
import Foundation

struct HTTPEncoder {

    /// Appends the head of `response` to `bytes`, then `body`. The head is its status line, its
    /// headers sorted by name and an empty line.
    static func encodeResponseHead(_ response: HTTPResponse, followedBy body: Data = Data(), into bytes: inout [UInt8]) {
        let headers = makeHeaders(for: response).storage.sorted { $0.key.rawValue < $1.key.rawValue }
        let code = String(response.statusCode.code)

        // The span can't grow, so this counts every byte written below. It's an upper bound:
        // each value is counted with a line of its own, though some share one.
        var capacity = response.version.rawValue.utf8.count + code.utf8.count + response.statusCode.phrase.utf8.count + 6
        for (header, values) in headers {
            capacity += (header.rawValue.utf8.count + 4) * max(values.count, 1)
            capacity += values.reduce(0) { $0 + $1.utf8.count }
        }

        bytes.append(addingCapacityIfAvailable: capacity + body.count) { span in
            span.append(response.version.rawValue)
            span.append(.space)
            span.append(code)
            span.append(.space)
            span.append(response.statusCode.phrase)
            span.appendLineEnd()
            for (header, values) in headers {
                if HTTPHeaders.canCombineValues(for: header) {
                    // RFC 9110 §5.3: the values of a field that is a list share a line, separated by commas
                    span.append(header.rawValue)
                    span.append(.colon)
                    span.append(.space)
                    for (index, value) in values.enumerated() {
                        if index > 0 {
                            span.append(.comma)
                            span.append(.space)
                        }
                        span.append(value)
                    }
                    span.appendLineEnd()
                } else {
                    for value in values {
                        span.append(header.rawValue)
                        span.append(.colon)
                        span.append(.space)
                        span.append(value)
                        span.appendLineEnd()
                    }
                }
            }
            span.appendLineEnd()
            span.append(body)
        }
    }

    /// The headers of `response`, with the Content-Length or Transfer-Encoding of its body.
    static func makeHeaders(for response: HTTPResponse) -> HTTPHeaders {
        var headers = response.headers
        if let contentLength = makeContentLength(from: response.payload),
           headers[.contentLength] == nil {
            headers[.contentLength] = String(contentLength)
        } else if let encoding = makeTransferEncoding(from: response.payload) {
            headers.addValue(encoding, for: .transferEncoding)
        }
        return headers
    }

    static func makeContentLength(from payload: HTTPResponse.Payload) -> Int? {
        switch payload {
        case .httpBody(let sequence):
            return sequence.count
        case .webSocket, .tunnel:
            return nil
        }
    }

    static func makeTransferEncoding(from payload: HTTPResponse.Payload) -> String? {
        switch payload {
        case .httpBody(let sequence) where sequence.count == nil:
            return "chunked"
        default:
            return nil
        }
    }

    static func makeHeaderLines(from request: HTTPRequest) -> [String] {
        let status = [request.method.rawValue,
                      makePercentEncoded(from: request),
                      request.version.rawValue].joined(separator: " ")

        var httpHeaders = request.headers
        httpHeaders[.contentLength] = String(request.bodySequence.count ?? 0)
        let headers = httpHeaders.map { "\($0.key.rawValue): \($0.value)" }

        return [status] + headers + ["\r\n"]
    }

    static func makePercentEncoded(from request: HTTPRequest) -> String {
        var comps = URLComponents()
        comps.path = request.path
        comps.queryItems = request.query.map { URLQueryItem(name: $0.name, value: $0.value) }
        guard let query = comps.percentEncodedQuery, !query.isEmpty else {
            return comps.percentEncodedPath
        }
        return "\(comps.percentEncodedPath)?\(query)"
    }

    static func encodeRequest(_ request: HTTPRequest) async throws -> Data {
        var data = makeHeaderLines(from: request)
            .joined(separator: "\r\n")
            .data(using: .utf8)!

        try await data.append(request.bodyData)

        return data
    }

    static func makeTarget(path: String, query: [HTTPRequest.QueryItem]) -> HTTPRequest.Target {
        var comps = URLComponents()
        comps.path = path
        comps.queryItems = query.map { .init(name: $0.name, value: $0.value) }
        return HTTPRequest.Target(
            path: comps.percentEncodedPath,
            query: comps.percentEncodedQuery ?? ""
        )
    }
}

private extension OutputSpan<UInt8> {

    /// Appends the UTF-8 bytes of `string`.
    @_lifetime(self: copy self)
    mutating func append(_ string: String) {
        var string = string
        string.withUTF8 { append(UnsafeRawBufferPointer($0)) }
    }

    @_lifetime(self: copy self)
    mutating func append(_ data: Data) {
        data.withUnsafeBytes { append($0) }
    }

    @_lifetime(self: copy self)
    mutating func append(_ bytes: UnsafeRawBufferPointer) {
        withUnsafeMutableBufferPointer { buffer, count in
            precondition(bytes.count <= buffer.count - count, "OutputSpan capacity overflow")
            UnsafeMutableRawBufferPointer(UnsafeMutableBufferPointer(rebasing: buffer[count...])).copyMemory(from: bytes)
            count += bytes.count
        }
    }

    @_lifetime(self: copy self)
    mutating func appendLineEnd() {
        append(.carriageReturn)
        append(.lineFeed)
    }
}
