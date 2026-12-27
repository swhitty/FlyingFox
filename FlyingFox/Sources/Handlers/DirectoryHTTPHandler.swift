//
//  DirectoryHTTPHandler.swift
//  FlyingFox
//
//  Created by Huw Rowlands on 20/03/2022.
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

import Foundation

public struct DirectoryHTTPHandler: HTTPHandler {

    private(set) var root: URL?
    let serverPath: String
    let cacheControl: [HTTPCacheControl.ResponseDirective]
    let directoryIndex: String?

    /// - Parameter directoryIndex: The name of the file, such as `"index.html"`, to serve for a request
    ///   that resolves to a directory. A directory without that file is `HTTP 404`.
    public init(root: URL,
                serverPath: String = "/",
                cacheControl: [HTTPCacheControl.ResponseDirective] = [.private],
                directoryIndex: String? = nil) {
        self.root = root
        self.serverPath = serverPath
        self.cacheControl = cacheControl
        self.directoryIndex = directoryIndex
    }

    /// - Parameter directoryIndex: The name of the file, such as `"index.html"`, to serve for a request
    ///   that resolves to a directory. A directory without that file is `HTTP 404`.
    public init(bundle: Bundle,
                subPath: String = "",
                serverPath: String,
                cacheControl: [HTTPCacheControl.ResponseDirective] = [.private],
                directoryIndex: String? = nil) {
        self.root = bundle.resourceURL?.appendingPathComponent(subPath)
        self.serverPath = serverPath
        self.cacheControl = cacheControl
        self.directoryIndex = directoryIndex
    }

    public func handleRequest(_ request: HTTPRequest) async throws -> HTTPResponse {
        guard var filePath = makeFileURL(for: request.path) else {
            return HTTPResponse(statusCode: .notFound)
        }

        if let directoryIndex, Self.isDirectory(filePath) {
            filePath.appendPathComponent(directoryIndex)
        }

        do {
            var headers: HTTPHeaders = [
                .contentType: FileHTTPHandler.makeContentType(for: filePath.absoluteString),
                .cacheControl: cacheControl.getSerializedValue(),
                .date: HTTPDate.string(from: Date())
            ]

            headers[.lastModified] = HTTPCacheControl.getExpiresValue(for: filePath)
            headers[.eTag] = HTTPCacheControl.getETagValue(for: filePath)

            if HTTPCacheControl.isNotModified(request, eTag: headers[.eTag], lastModified: headers[.lastModified]) {
                return HTTPResponse(statusCode: .notModified,
                                    headers: headers)
            }

            return try HTTPResponse(
                statusCode: .ok,
                headers: headers,
                body: HTTPBodySequence(file: filePath)
            )
        } catch {
            return HTTPResponse(statusCode: .notFound)
        }
    }

    func makeFileURL(for requestPath: String) -> URL? {
        let compsA = serverPath
            .split(separator: "/", omittingEmptySubsequences: true)
            .joined(separator: "/")

        let compsB = requestPath
            .split(separator: "/", omittingEmptySubsequences: true)
            .joined(separator: "/")

        guard compsB.hasPrefix(compsA) else { return nil }
        let subPath = String(compsB.dropFirst(compsA.count))
        // `hasPrefix` matches raw characters, so a request path that merely shares a
        // string prefix with `serverPath` (e.g. `/subfolder` against a `/sub` mount)
        // would otherwise resolve. Require the match to end on a path-component boundary.
        guard compsA.isEmpty || subPath.isEmpty || subPath.utf8.first == UInt8(ascii: "/") else { return nil }
        guard !Self.containsParentSegment(subPath) else { return nil }
        return root?.appendingPathComponent(subPath)
    }

    // Asks the file system, because `makeFileURL` drops the trailing slash of the request path.
    // `fileExists` follows symbolic links, so a link to a directory is a directory.
    static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    // A ".." segment would resolve to a file outside of root.
    static func containsParentSegment(_ path: String) -> Bool {
        // split on bytes: "/" followed by a combining scalar is a single Character.
        // "\\" is also a path separator on Windows.
        path.utf8
            .split { $0 == UInt8(ascii: "/") || $0 == UInt8(ascii: "\\") }
            .contains { $0.elementsEqual("..".utf8) }
    }
    
}
