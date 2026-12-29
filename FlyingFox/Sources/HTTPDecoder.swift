//
//  HTTPDecoder.swift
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

struct HTTPDecoder {

    var sharedRequestBufferSize: Int
    var sharedRequestReplaySize: Int

    func decodeRequest(from bytes: AsyncBufferingSequence) async throws -> HTTPRequest {
        // read the request line and headers from the buffer in one pass
        var head: Head?
        _ = try await bytes.scanBuffer { buffer, isComplete in
            guard let (consumed, result) = try Self.scanHead(buffer, isComplete: isComplete) else { return nil }
            head = result
            return consumed
        }
        guard let head else {
            throw SequenceTerminationError()
        }
        let body = try await readBody(
            from: bytes,
            contentLength: head.headers.values(for: .contentLength).first,
            transferEncoding: head.headers.values(for: .transferEncoding).first
        )

        return HTTPRequest(
            method: head.requestLine.method,
            version: head.requestLine.version,
            target: head.requestLine.target,
            headers: head.headers,
            body: body
        )
    }

    func decodeResponse(from bytes: some AsyncBufferedSequence<UInt8>) async throws -> HTTPResponse {
        let comps = try await bytes.lines.takeNext()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard comps.count == 3,
              let code = Int(comps[1]) else {
            throw Error("Invalid Status Line")
        }

        let version = HTTPVersion(String(comps[0]))
        let statusCode = HTTPStatusCode(code, phrase: String(comps[2]))

        let headers = try await readHeaders(from: bytes)
        let body = try await readBody(
            from: bytes,
            contentLength: headers[.contentLength],
            transferEncoding: headers[.transferEncoding]
        )

        return HTTPResponse(
            version: version,
            statusCode: statusCode,
            headers: headers,
            body: try await body.get()
        )
    }

    func readComponents(from target: String) -> (path: String, query: [HTTPRequest.QueryItem]) {
        makeComponents(from: makeTarget(from: target))
    }

    func makeTarget(from target: some StringProtocol) -> HTTPRequest.Target {
        let comps = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let path = comps.first ?? ""
        let query = comps.count > 1 ? comps[1] : ""
        return HTTPRequest.Target(
            path: String(path),
            query: String(query)
        )
    }

    func makeComponents(from target: HTTPRequest.Target) -> (path: String, query: [HTTPRequest.QueryItem]) {
        if target.query().isEmpty, Self.isStandardizedPath(target.path()) {
            return (target.path(), [])
        }
        return makeComponents(from: URLComponents(string: target.rawValue))
    }

    func makeComponents(from comps: URLComponents?) -> (path: String, query: [HTTPRequest.QueryItem]) {
        let path = (comps?.percentEncodedPath).flatMap(HTTPDecoder.standardizePath) ?? ""
        let query = comps?.queryItems?.map {
            HTTPRequest.QueryItem(name: $0.name, value: $0.value ?? "")
        }
        return (path, query ?? [])
    }

    func readHeader(from line: String) throws -> (header: HTTPHeader, value: String) {
        try Self.readHeader(from: Array(line.utf8)[...])
    }

    static func readHeader(from line: ArraySlice<UInt8>) throws -> (header: HTTPHeader, value: String) {
        try readHeader(from: ASCIIBytes(line.span))
    }

    /// Reads one header line, without its line feed.
    ///
    /// RFC 9112 §5 — `field-line = field-name ":" OWS field-value OWS`
    static func readHeader(from line: consuming ASCIIBytes) throws -> (header: HTTPHeader, value: String) {
        // RFC 9112 §2.2 — lines end with CRLF; a line split at its LF still has the CR.
        line.removeLast(.carriageReturn)

        // RFC 9110 §5.1 — `field-name = token`, and §5.6.2 — `token = 1*tchar`.
        let name = line.readPrefix(of: .token)
        guard line.read(.colon) else {
            throw makeInvalidHeaderError(name: name, remaining: line)
        }
        guard !name.isEmpty else {
            throw Error("Invalid Header: empty name")
        }

        // RFC 9110 §5.5 — a field value has no leading or trailing whitespace. CR, LF and NUL MUST
        // be rejected or replaced, and no other control character but tab is valid. It may contain
        // obs-text (0x80–0xFF), which is decoded as UTF-8.
        line.trim(.optionalWhitespace)
        guard !line.contains(.fieldValueControl) else {
            throw Error("Invalid Header: control character in value")
        }
        return (HTTPHeader(name.makeRepairedString()), try line.makeString())
    }

    private static func makeInvalidHeaderError(name: borrowing ASCIIBytes, remaining: consuming ASCIIBytes) -> Error {
        guard remaining.contains(.colon) else {
            return Error("Invalid Header: missing colon")
        }
        // RFC 9112 §5.1 — a server MUST reject whitespace between the field name and the colon.
        remaining.trimPrefix(.optionalWhitespace)
        if !name.isEmpty, remaining.first == .colon {
            return Error("Invalid Header: whitespace before colon")
        }
        return Error("Invalid Header: invalid name")
    }

    func readHeaders(from bytes: some AsyncBufferedSequence<UInt8>) async throws -> HTTPHeaders {
        try await bytes
            .lines
            .prefix { $0 != "\r" && $0 != "" }
            .map { try Self.readHeader(from: Array($0.utf8)[...]) }
            .reduce(into: HTTPHeaders()) { try Self.addValue($1.value, for: $1.header, to: &$0) }
    }

    private static func addValue(_ value: String, for header: HTTPHeader, to headers: inout HTTPHeaders) throws {
        // RFC 9112 §6.3 #5 — a repeated Content-Length is only valid when every value is the same.
        if header == .contentLength, let length = headers[.contentLength] {
            guard value == length else {
                throw Error("Conflicting Content-Length: \(length), \(value)")
            }
            return
        }
        headers.addValue(value, for: header)
    }

    /// A request's first line and its headers.
    struct Head: Sendable {
        var requestLine: RequestLine
        var headers: HTTPHeaders
    }

    struct RequestLine: Sendable {
        var method: HTTPMethod
        var target: HTTPRequest.Target
        var version: HTTPVersion
    }

    /// Reads the request line and the header lines up to the first empty line from the buffer, in
    /// place, splitting lines the same way `lines` does: on `\n`, keeping any `\r`, and ending at
    /// a line that is empty or `\r`.
    /// Returns nil while the buffer holds no complete head and more bytes may come.
    @Sendable
    static func scanHead(_ buffer: Span<UInt8>, isComplete: Bool) throws -> (consumed: Int, result: Head)? {
        // find the end of the head first, so that nothing is parsed twice when it arrives in parts
        guard let count = countHead(in: ASCIIBytes(buffer), isComplete: isComplete) else {
            return nil
        }

        var head = ASCIIBytes(buffer.extracting(0..<count))
        guard let firstLine = head.readLine(allowingUnterminated: true) else {
            return nil
        }
        let requestLine = try readRequestLine(from: firstLine)

        var headers = HTTPHeaders()
        // enough for most requests, so that adding headers doesn't rehash the ones before
        headers.storage.reserveCapacity(8)
        while let line = head.readLine(allowingUnterminated: true), !isEmptyLine(line) {
            let (header, value) = try readHeader(from: line)
            headers.setValues([value], for: header)
        }
        guard let requestLine else {
            throw Error("No HTTP Method")
        }
        return (count, Head(requestLine: requestLine, headers: headers))
    }

    /// Reads the first line of a request, with or without its CR. Returns nil when a part is missing.
    ///
    /// RFC 9112 §3 — `request-line = method SP request-target SP HTTP-version`
    static func readRequestLine(from line: consuming ASCIIBytes) throws -> RequestLine? {
        line.trim(.whitespace)
        guard let method = line.readElement(separatedBy: .space) else {
            return nil
        }
        let name = try method.makeString()

        while line.read(.space) { }
        guard var target = line.readElement(separatedBy: .space) else {
            return nil
        }
        // RFC 3986 §3.4 — the query starts after the first "?".
        let path = try target.readElement(separatedBy: .questionMark)?.makeString() ?? ""
        let query = try target.makeString()

        guard !line.isEmpty else {
            return nil
        }
        return RequestLine(
            method: HTTPMethod(name),
            target: HTTPRequest.Target(path: path, query: query),
            version: HTTPVersion(try line.makeString())
        )
    }

    /// The number of bytes up to and including the empty line that ends the head, or every byte
    /// when the sequence ends first. Returns nil while the head is incomplete.
    private static func countHead(in buffer: consuming ASCIIBytes, isComplete: Bool) -> Int? {
        let count = buffer.count
        // the request line
        guard let _ = buffer.readLine() else {
            return isComplete && count > 0 ? count : nil
        }
        while let line = buffer.readLine() {
            if isEmptyLine(line) {
                return count - buffer.count
            }
        }
        // the last line has no line feed
        return isComplete ? count : nil
    }

    private static func isEmptyLine(_ line: borrowing ASCIIBytes) -> Bool {
        line.isEmpty || (line.count == 1 && line.first == .carriageReturn)
    }

    func readBody(
        from bytes: some AsyncBufferedSequence<UInt8>,
        contentLength: String?,
        transferEncoding: String?
    ) async throws -> HTTPBodySequence {
        guard sharedRequestBufferSize > 0 else {
            throw SocketError.disconnected
        }

        // RFC 9112 §6.1 — reject simultaneous Content-Length and Transfer-Encoding.
        if transferEncoding != nil && contentLength != nil {
            throw Error("Content-Length and Transfer-Encoding cannot both be present")
        }

        // RFC 9112 §6.3 #3 — Transfer-Encoding takes precedence. §6.1 requires
        // `chunked` to be the final coding when present; only `chunked` is supported here.
        if let transferEncoding {
            let tokens = transferEncoding
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            guard tokens.last == "chunked" else {
                throw Error("Unsupported Transfer-Encoding: \(transferEncoding)")
            }
            return HTTPBodySequence(
                chunked: bytes,
                suggestedBufferSize: sharedRequestBufferSize
            )
        }

        // RFC 9112 §6.3 #5 — invalid Content-Length is an unrecoverable framing error.
        let length: Int
        if let contentLength {
            guard let parsed = Int(contentLength), parsed >= 0 else {
                throw Error("Invalid Content-Length: \(contentLength)")
            }
            length = parsed
        } else {
            length = 0
        }

        if length <= sharedRequestBufferSize {
            return try await HTTPBodySequence(data: readData(from: bytes, length: length), suggestedBufferSize: length)
        } else if length <= sharedRequestReplaySize {
            return HTTPBodySequence(shared: bytes, count: length, suggestedBufferSize: sharedRequestBufferSize)
        } else {
            let prefix = AsyncBufferedPrefixSequence(base: bytes, count: length)
            return HTTPBodySequence(from: prefix, count: length, suggestedBufferSize: sharedRequestBufferSize)
        }
    }

    private func readData(from bytes: some AsyncBufferedSequence<UInt8>, length: Int) async throws -> Data {
        var iterator = bytes.makeAsyncIterator()
        guard let buffer = try await iterator.nextBuffer(count: length),
              buffer.count == length else {
            throw SocketError.disconnected
        }
        return Data(buffer)
    }
}

extension HTTPDecoder {

    init() {
        self.init(sharedRequestBufferSize: 128, sharedRequestReplaySize: 1024)
    }

    struct Error: LocalizedError {
        var errorDescription: String?

        init(_ description: String) {
            self.errorDescription = description
        }
    }
}

extension AsyncSequence where Element == UInt8 {

    // some AsyncSequence<String>
    var lines: AsyncThrowingMapSequence<CollectUntil<Self>, String> {
        collectStrings(separatedBy: "\n")
    }
}
