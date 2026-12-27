//
//  DirectoryHTTPHandlerTests.swift
//  FlyingFox
//
//  Created by Simon Whitty on 5/03/2023.
//  Copyright © 2023 Simon Whitty. All rights reserved.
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

struct DirectoryHTTPHandlerTests {

    @Test
    func directoryHandler_ReturnsFile() async throws {
        let handler = DirectoryHTTPHandler(bundle: .module, subPath: "Stubs", serverPath: "server/path")

        let response = try await handler.handleRequest(.make(path: "server/path/fish.json"))
        #expect(response.statusCode == .ok)
        #expect(response.headers[.contentType] == "application/json")
        #expect(
            try await response.bodyString == #"{"fish": "cakes"}"#
        )
    }

    @Test
    func directoryHandler_PlainInitialiser_ReturnsFile() async throws {
        let root = try #require(Bundle.module.url(forResource: "Stubs", withExtension: nil))
        let handler = DirectoryHTTPHandler(root: root, serverPath: "server/path")

        let response = try await handler.handleRequest(.make(path: "server/path/fish.json"))
        #expect(response.statusCode == .ok)
        #expect(response.headers[.contentType] == "application/json")
        #expect(
            try await response.bodyString == #"{"fish": "cakes"}"#
        )
    }

    @Test
    func directoryHandler_ReturnsSubDirectoryFile() async throws {
        let handler = DirectoryHTTPHandler.directory(for: .module, subPath: "Stubs", serverPath: "server/path")

        let response = try await handler.handleRequest(.make(path: "server/path/subdir/vinegar.json"))
        #expect(response.statusCode == .ok)
        #expect(response.headers[.contentType] == "application/json")
        #expect(
            try await response.bodyString == #"{"type": "malt"}"#
        )
    }

    @Test
    func directoryHandler_streamsBody_fromFile() async throws {
        let handler = DirectoryHTTPHandler(bundle: .module, subPath: "Stubs", serverPath: "server/path")

        let response = try await handler.handleRequest(.make(path: "server/path/fish.json"))
        guard case .httpBody(let body) = response.payload else {
            Issue.record("expected .httpBody payload")
            return
        }
        #expect(body.storage.sequence is AsyncBufferedFileSequence)
    }

    @Test
    func directoryHandler_setsCacheHeaders_on200() async throws {
        let handler = DirectoryHTTPHandler(bundle: .module, subPath: "Stubs", serverPath: "server/path")

        let response = try await handler.handleRequest(.make(path: "server/path/fish.json"))
        #expect(response.statusCode == .ok)
        #expect(response.headers[.cacheControl]?.isEmpty == false)
        #expect(response.headers[.date]?.isEmpty == false)
        #expect(response.headers[.lastModified]?.isEmpty == false)
        #expect(response.headers[.eTag]?.isEmpty == false)
    }

    @Test
    func directoryHandler_returns304_whenIfModifiedSinceMatches() async throws {
        let handler = DirectoryHTTPHandler(bundle: .module, subPath: "Stubs", serverPath: "server/path")

        let initial = try await handler.handleRequest(.make(path: "server/path/fish.json"))
        let lastModified = try #require(initial.headers[.lastModified])

        let response = try await handler.handleRequest(.make(
            path: "server/path/fish.json",
            headers: [.ifModifiedSince: lastModified]
        ))
        #expect(response.statusCode == .notModified)
        #expect(response.headers[.lastModified] == lastModified)
    }

    @Test
    func directoryHandler_returns200_whenIfModifiedSinceDoesNotMatch() async throws {
        let handler = DirectoryHTTPHandler(bundle: .module, subPath: "Stubs", serverPath: "server/path")

        let response = try await handler.handleRequest(.make(
            path: "server/path/fish.json",
            headers: [.ifModifiedSince: "Mon, 01 Jan 1990 00:00:00 GMT"]
        ))
        #expect(response.statusCode == .ok)
    }

    @Test
    func directoryHandler_returns304_whenIfNoneMatchMatches() async throws {
        let handler = DirectoryHTTPHandler(bundle: .module, subPath: "Stubs", serverPath: "server/path")

        let initial = try await handler.handleRequest(.make(path: "server/path/fish.json"))
        let etag = try #require(initial.headers[.eTag])

        let response = try await handler.handleRequest(.make(
            path: "server/path/fish.json",
            headers: [.ifNoneMatch: etag]
        ))
        #expect(response.statusCode == .notModified)
        #expect(response.headers[.eTag] == etag)
    }

    @Test
    func directoryHandler_returns200_whenIfNoneMatchDoesNotMatch() async throws {
        let handler = DirectoryHTTPHandler(bundle: .module, subPath: "Stubs", serverPath: "server/path")

        let response = try await handler.handleRequest(.make(
            path: "server/path/fish.json",
            headers: [.ifNoneMatch: "\"deadbeef-0\""]
        ))
        #expect(response.statusCode == .ok)
    }

    @Test
    func directoryHandler_Returns404WhenFileDoesNotExist() async throws {
        let handler = DirectoryHTTPHandler.directory(for: .module, subPath: "Stubs", serverPath: "server/path")

        let response = try await handler.handleRequest(.make())
        #expect(response.statusCode == .notFound)
    }

    @Test
    func directoryHandler_Returns404WhenRequestHasPathButFileDoesNotExist() async throws {
        let handler = DirectoryHTTPHandler(bundle: .module, subPath: "Stubs", serverPath: "server/path")

        let response = try await handler.handleRequest(.make(path: "server/path/subdir/guitars.json"))
        #expect(response.statusCode == .notFound)
    }

    @Test
    func directoryHandler_ServesDirectoryIndex_forDirectory() async throws {
        let handler = DirectoryHTTPHandler(bundle: .module, subPath: "Stubs/site", serverPath: "server/path", directoryIndex: "index.html")

        let response = try await handler.handleRequest(.make(path: "server/path/docs/"))
        #expect(response.statusCode == .ok)
        #expect(response.headers[.contentType] == "text/html")
        #expect(try await response.bodyString == "<h1>docs</h1>")
    }

    @Test
    func directoryHandler_ServesDirectoryIndex_forRoot() async throws {
        let handler = DirectoryHTTPHandler(bundle: .module, subPath: "Stubs/site", serverPath: "server/path", directoryIndex: "index.html")

        let response = try await handler.handleRequest(.make(path: "server/path/"))
        #expect(response.statusCode == .ok)
        #expect(try await response.bodyString == "<h1>home</h1>")

        let withoutSlash = try await handler.handleRequest(.make(path: "server/path"))
        #expect(withoutSlash.statusCode == .ok)
        #expect(try await withoutSlash.bodyString == "<h1>home</h1>")
    }

    @Test
    func directoryHandler_ServesDirectoryIndex_forRoot_withoutServerPath() async throws {
        let root = try #require(Bundle.module.url(forResource: "Stubs/site", withExtension: nil))
        let handler = DirectoryHTTPHandler(root: root, directoryIndex: "index.html")

        let response = try await handler.handleRequest(.make(path: "/"))
        #expect(response.statusCode == .ok)
        #expect(try await response.bodyString == "<h1>home</h1>")
    }

    @Test
    func directoryHandler_ServesDirectoryIndex_forDirectoryWithoutTrailingSlash() async throws {
        let handler = DirectoryHTTPHandler(bundle: .module, subPath: "Stubs/site", serverPath: "server/path", directoryIndex: "index.html")

        let response = try await handler.handleRequest(.make(path: "server/path/docs"))
        #expect(response.statusCode == .ok)
        #expect(try await response.bodyString == "<h1>docs</h1>")
    }

    @Test
    func directoryHandler_ServesDirectoryIndex_withCacheHeaders() async throws {
        let handler = DirectoryHTTPHandler(bundle: .module, subPath: "Stubs/site", serverPath: "server/path", directoryIndex: "index.html")

        let initial = try await handler.handleRequest(.make(path: "server/path/docs/"))
        #expect(try await initial.bodyString == "<h1>docs</h1>")
        let eTag = try #require(initial.headers[.eTag])
        #expect(initial.headers[.lastModified]?.isEmpty == false)

        let response = try await handler.handleRequest(.make(
            path: "server/path/docs/",
            headers: [.ifNoneMatch: eTag]
        ))
        #expect(response.statusCode == .notModified)
    }

    @Test
    func directoryHandler_Returns404ForDirectory_withoutIndexFile() async throws {
        let handler = DirectoryHTTPHandler(bundle: .module, subPath: "Stubs", serverPath: "server/path", directoryIndex: "index.html")

        // Stubs/subdir exists, but has no index.html
        let response = try await handler.handleRequest(.make(path: "server/path/subdir/"))
        #expect(response.statusCode == .notFound)
    }

    @Test
    func directoryHandler_StillServesFiles_withDirectoryIndex() async throws {
        let handler = DirectoryHTTPHandler(bundle: .module, subPath: "Stubs", serverPath: "server/path", directoryIndex: "index.html")

        let file = try await handler.handleRequest(.make(path: "server/path/subdir/vinegar.json"))
        #expect(file.statusCode == .ok)
        #expect(try await file.bodyString == #"{"type": "malt"}"#)

        let index = try await handler.handleRequest(.make(path: "server/path/site/docs/index.html"))
        #expect(index.statusCode == .ok)
        #expect(try await index.bodyString == "<h1>docs</h1>")

        let missing = try await handler.handleRequest(.make(path: "server/path/site/docs/missing.html"))
        #expect(missing.statusCode == .notFound)
    }

    @Test
    func directoryHandler_Returns404WhenPathLeavesRoot_withDirectoryIndex() async throws {
        let root = try #require(Bundle.module.url(forResource: "Stubs/site/docs", withExtension: nil))
        let handler = DirectoryHTTPHandler(root: root, serverPath: "server/path", directoryIndex: "index.html")

        // Stubs/site/index.html exists, but is outside of Stubs/site/docs
        let response = try await handler.handleRequest(.make(path: "server/path/../"))
        #expect(response.statusCode == .notFound)
    }

    @Test
    func fileURL_isRelative_toServerPath() {
        let handler = DirectoryHTTPHandler(root: URL(fileURLWithPath: "/temp"),
                                           serverPath: "/sub/folder")

        #expect(
            handler.makeFileURL(for: "/sub/folder/fish/chips") == URL(fileURLWithPath: "/temp/fish/chips")
        )

        #expect(
            handler.makeFileURL(for: "/sub/file/fish/chips") == nil
        )
    }

    @Test
    func fileURL_requiresPathComponentBoundary_notStringPrefix() {
        let handler = DirectoryHTTPHandler(root: URL(fileURLWithPath: "/temp"),
                                           serverPath: "/sub/folder")

        // A request path that merely shares a string prefix with `serverPath`, but is
        // not actually within the `serverPath` mount, must not resolve to a file.
        #expect(
            handler.makeFileURL(for: "/sub/foldernew/fish/chips") == nil
        )

        let shortHandler = DirectoryHTTPHandler(root: URL(fileURLWithPath: "/temp"),
                                                serverPath: "sub")

        #expect(
            shortHandler.makeFileURL(for: "subfolder/a") == nil
        )

        // Matching at a path-component boundary still resolves as before.
        #expect(
            shortHandler.makeFileURL(for: "sub/a") == URL(fileURLWithPath: "/temp/a")
        )
    }

    @Test
    func directoryHandler_Returns404WhenPathOnlySharesPrefixWithServerPath() async throws {
        let handler = DirectoryHTTPHandler(bundle: .module, subPath: "Stubs", serverPath: "server/path")

        // without a component boundary this would serve Stubs/subdir/vinegar.json
        let response = try await handler.handleRequest(.make(path: "server/pathsubdir/vinegar.json"))
        #expect(response.statusCode == .notFound)
    }

    @Test
    func fileURL_resolvesFileName_startingWithCombiningScalar() {
        let handler = DirectoryHTTPHandler(root: URL(fileURLWithPath: "/temp"),
                                           serverPath: "sub")

        // U+0301 joins the preceding "/" into a single Character
        #expect(
            handler.makeFileURL(for: "sub/\u{301}a.txt") == URL(fileURLWithPath: "/temp/\u{301}a.txt")
        )
    }

    @Test
    func directoryHandler_Returns404WhenPathLeavesRoot() async throws {
        let root = try #require(Bundle.module.url(forResource: "Stubs", withExtension: nil))
        let handler = DirectoryHTTPHandler(root: root.appendingPathComponent("subdir"), serverPath: "server/path")

        // Stubs/fish.json exists, but is outside of Stubs/subdir
        let response = try await handler.handleRequest(.make(path: "server/path/../fish.json"))
        #expect(response.statusCode == .notFound)

        let inside = try await handler.handleRequest(.make(path: "server/path/vinegar.json"))
        #expect(inside.statusCode == .ok)
    }

    @Test(arguments: [
        "sub/../secret",
        "sub/..",
        "sub/../",
        "sub/a/../../secret",
        "sub/a/../b",
        "sub/../\u{301}secret",
        "sub/..\\secret",
        "sub/a\\..\\..\\secret"
    ])
    func fileURL_isNil_whenPathContainsParentSegment(path: String) {
        let handler = DirectoryHTTPHandler(root: URL(fileURLWithPath: "/temp"),
                                           serverPath: "sub")

        #expect(handler.makeFileURL(for: path) == nil)
    }

    @Test
    func fileURL_isNil_whenPathContainsParentSegment_withoutServerPath() {
        let handler = DirectoryHTTPHandler(root: URL(fileURLWithPath: "/temp"))

        #expect(handler.makeFileURL(for: "/../secret") == nil)
        #expect(handler.makeFileURL(for: "a/../../secret") == nil)
    }

    @Test
    func fileURL_resolvesFileNames_containingDots() {
        let handler = DirectoryHTTPHandler(root: URL(fileURLWithPath: "/temp"),
                                           serverPath: "sub")

        #expect(
            handler.makeFileURL(for: "sub/..a/b..c/d...") == URL(fileURLWithPath: "/temp/..a/b..c/d...")
        )
        #expect(
            handler.makeFileURL(for: "sub/./a") == URL(fileURLWithPath: "/temp/./a")
        )
    }

    @Test
    func serverPath_doesNotRequier_leadingSlash() {
        let handler = DirectoryHTTPHandler(root: URL(fileURLWithPath: "/temp"),
                                           serverPath: "sub/folder")

        #expect(
            handler.makeFileURL(for: "/sub/folder/fish/chips") ==  URL(fileURLWithPath: "/temp/fish/chips")
        )
    }

    @Test
    func serverPath_doesNotRequire_trailingSlash() {
        let handler = DirectoryHTTPHandler(root: URL(fileURLWithPath: "/temp/file"),
                                           serverPath: "sub")

        #expect(
            handler.makeFileURL(for: "sub/a") == URL(fileURLWithPath: "/temp/file/a")
        )
    }

    @Test
    func serverPath_IsNotRequired() {
        let handler = DirectoryHTTPHandler(root: URL(fileURLWithPath: "/temp/file"))

        #expect(
            handler.makeFileURL(for: "sub/a") == URL(fileURLWithPath: "/temp/file/sub/a")
        )
    }

    @Test
    func serverPath_doesNotRequire_canBeEmpty() {
        let handler = DirectoryHTTPHandler(root: URL(fileURLWithPath: "/temp/file"),
                                           serverPath: "")

        #expect(
            handler.makeFileURL(for: "sub/a") == URL(fileURLWithPath: "/temp/file/sub/a")
        )
    }
}
