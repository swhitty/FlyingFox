//
//  HTTPRouteMatcherTests.swift
//  FlyingFox
//
//  Created by Simon Whitty on 19/12/2026.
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
import Foundation
import Testing

struct HTTPRouteMatcherTests {

    @Test(arguments: [
        "/fish", "GET /fish", "POST /fish", "/fish/chips", "/fish/*", "*", "/*",
        "/FISH/:id", "/fish/:id?qty=:qty", "/fish?qty=1", "/fish?qty=2"
    ])
    func matchesLikePatternMatch(route: String) async {
        let route = HTTPRoute(route)
        for request in [
            HTTPRequest.make(path: "/fish"),
            .make(method: .POST, path: "/fish"),
            .make(path: "/fish/chips", query: [.init(name: "qty", value: "1")]),
            .make(path: "/", query: [.init(name: "qty", value: "1")]),
            .make(path: "")
        ] {
            let expected = await route ~= request
            let matched = await HTTPRouteMatcher(request).matches(route)
            let matchedOperator = await route ~= HTTPRouteMatcher(request)
            #expect(matched == expected)
            #expect(matchedOperator == expected)
        }
    }

    @Test
    func matchesOneRequestAgainstManyRoutes() async {
        let matcher = HTTPRouteMatcher(.make(method: .PUT, path: "/account/42"))

        #expect(await !matcher.matches("GET /account/:id"))
        #expect(await !matcher.matches("PUT /account"))
        #expect(await matcher.matches("PUT /account/:id"))
        #expect(await matcher.matches("/account/*"))
    }

    @Test
    func matchesHeaders() async {
        let route = HTTPRoute("/fish", headers: [.contentType: "json"])

        #expect(await HTTPRouteMatcher(.make(path: "/fish", headers: [.contentType: "json"])).matches(route))
        #expect(await !HTTPRouteMatcher(.make(path: "/fish", headers: [.contentType: "xml"])).matches(route))
    }

    @Test
    func matchesBody() async {
        let route = HTTPRoute("POST /fish", body: BodyPattern(text: "chips"))

        #expect(await HTTPRouteMatcher(.make(method: .POST, path: "/fish", body: Data("chips".utf8))).matches(route))
        #expect(await !HTTPRouteMatcher(.make(method: .POST, path: "/fish", body: Data("peas".utf8))).matches(route))
    }

    @Test
    func parameters() {
        let matcher = HTTPRouteMatcher(.make(path: "/fish/42/chips", query: [.init(name: "qty", value: "3")]))

        #expect(matcher.parameters(of: "/fish/:id/:side?qty=:qty") == [
            .init(name: "id", value: "42"),
            .init(name: "side", value: "chips"),
            .init(name: "qty", value: "3")
        ])
        #expect(matcher.parameters(of: "/fish/*").isEmpty)
    }

    @Test
    func handleMatchedRequest_SetsRouteParameters() async throws {
        let matcher = HTTPRouteMatcher(.make(path: "/fish/42"))

        let response = try await RoutedHTTPHandler.handleMatchedRequest(matcher, to: "/fish/:id") { request in
            HTTPResponse(statusCode: .ok, body: Data((request.routeParameters["id"] ?? "").utf8))
        }
        #expect(try await response?.bodyData == Data("42".utf8))

        let skipped = try await RoutedHTTPHandler.handleMatchedRequest(matcher, to: "/chips/:id") { _ in
            HTTPResponse(statusCode: .ok)
        }
        #expect(skipped == nil)
    }
}

private struct BodyPattern: HTTPBodyPattern {
    var text: String

    func evaluate(_ body: Data) -> Bool {
        String(decoding: body, as: UTF8.self) == text
    }
}
