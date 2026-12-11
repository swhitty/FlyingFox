//
//  HTTPHeader.swift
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

public struct HTTPHeader: Sendable, RawRepresentable, Hashable {
    public var rawValue: String {
        didSet { folded = ASCII.lowercased(rawValue) }
    }

    // RFC 9110 §5.1 — field names are case-insensitive. The name with A–Z folded to a–z, made
    // once so that comparing and hashing don't fold it again.
    private var folded: String

    public init(rawValue: String) {
        self.rawValue = rawValue
        self.folded = ASCII.lowercased(rawValue)
    }

    public init(_ rawValue: String) {
        self.init(rawValue: rawValue)
    }

    public func hash(into hasher: inout Hasher) {
        folded.hash(into: &hasher)
    }

    public static func == (lhs: HTTPHeader, rhs: HTTPHeader) -> Bool {
        lhs.folded == rhs.folded
    }
}

public extension HTTPHeader {
    static let acceptRanges        = HTTPHeader("Accept-Ranges")
    static let authorization       = HTTPHeader("Authorization")
    static let cacheControl        = HTTPHeader("Cache-Control")
    static let cookie              = HTTPHeader("Cookie")
    static let connection          = HTTPHeader("Connection")
    static let contentDisposition  = HTTPHeader("Content-Disposition")
    static let contentEncoding     = HTTPHeader("Content-Encoding")
    static let contentLength       = HTTPHeader("Content-Length")
    static let contentRange        = HTTPHeader("Content-Range")
    static let contentType         = HTTPHeader("Content-Type")
    static let date                = HTTPHeader("Date")
    static let eTag                = HTTPHeader("ETag")
    static let host                = HTTPHeader("Host")
    static let ifModifiedSince     = HTTPHeader("If-Modified-Since")
    static let ifNoneMatch         = HTTPHeader("If-None-Match")
    static let lastModified        = HTTPHeader("Last-Modified")
    static let location            = HTTPHeader("Location")
    static let range               = HTTPHeader("Range")
    static let setCookie           = HTTPHeader("Set-Cookie")
    static let transferEncoding    = HTTPHeader("Transfer-Encoding")
    static let upgrade             = HTTPHeader("Upgrade")
    static let webSocketAccept     = HTTPHeader("Sec-WebSocket-Accept")
    static let webSocketKey        = HTTPHeader("Sec-WebSocket-Key")
    static let webSocketVersion    = HTTPHeader("Sec-WebSocket-Version")
    static let xForwardedFor       = HTTPHeader("X-Forwarded-For")
}
