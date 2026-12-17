//
//  RoutedHTTPHandler.swift
//  FlyingFox
//
//  Created by Simon Whitty on 12/04/2024.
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
@testable import FlyingSocks
import Foundation
#if !canImport(Darwin)
import Synchronization
#endif
import Testing

struct RoutedHTTPHandlerTests {

    @Test
    func routes_CanBeReplaced() async throws {
        // given
        var handler = RoutedHTTPHandler()

        // when
        handler.insertRoute("GET /fish", at: 0, to: MockHandler())
        handler.insertRoute("GET /chips", at: 0) { _ in throw HTTPUnhandledError() }

        // then
        #expect(
            handler.map(\.route.stringValue) == ["GET /chips", "GET /fish"]
        )

        // when
        handler[1] = ("POST /shrimp", MockHandler())

        // then
        #expect(
            handler.map(\.route.stringValue) == ["GET /chips", "POST /shrimp"]
        )

        // when
        handler.replaceSubrange(0..., with: [(HTTPRoute("POST /fish"), MockHandler())])

        // then
        #expect(
            handler.map(\.route.stringValue) == ["POST /fish"]
        )

        // when
        handler.removeAll()

        // then
        #expect(
            handler.isEmpty
        )
    }

    @Test
    func pathParameters() async throws {
        // given
        var handler = RoutedHTTPHandler()

        handler.appendRoute("GET /:id/hello?food=:food&qty=:qty") { request in
            let body = [
                request.routeParameters["id"],
                request.routeParameters["food"],
                request.routeParameters["qty"]
            ]
                .compactMap { $0 }
                .joined(separator: " ")
            return HTTPResponse(
                statusCode: .ok,
                body: body.data(using: .utf8)!
            )
        }

        // when then
        #expect(
            try await handler.handleRequest(.make("/10/hello?food=fish&qty=🐟")).bodyString == "10 fish 🐟"
        )

        #expect(
            try await handler.handleRequest(.make("/450/hello?qty=🍟&food=chips")).bodyString == "450 chips 🍟"
        )
    }

    @Test
    func parameterPackRoute() async throws {
        // given
        var handler = RoutedHTTPHandler()

        handler.appendRoute("GET /:id/hello?food=:food&qty=:qty") { (id: Int, food: String, qty: String) -> HTTPResponse in
            HTTPResponse(
                statusCode: .ok,
                body: "\(id * 2) \(food) \(qty)".data(using: .utf8)!
            )
        }

        // when then
        #expect(
            try await handler.handleRequest(.make("/10/hello?qty=🐟&food=fish")).bodyString == "20 fish 🐟"
        )

        #expect(
            try await handler.handleRequest(.make("/450/hello?food=shrimp&qty=🍤")).bodyString == "900 shrimp 🍤"
        )
    }

    @Test
    func handleMatchedRequest_matches() async throws {
        // given
        let request = HTTPRequest.make("/10/hello?food=fish&qty=🐟")
        let route = HTTPRoute("GET /:id/hello?food=:food&qty=:qty")

        // when
        let response = try await RoutedHTTPHandler.handleMatchedRequest(request, to: route) {
            #expect($0.routeParameters["id"] == "10")
            #expect($0.routeParameters["food"] == "fish")
            #expect($0.routeParameters["qty"] == "🐟")
            return HTTPResponse(statusCode: .ok)
        }

        // then
        #expect(response?.statusCode == .ok)
    }

    @Test
    func handleMatchedRequest_skips() async throws {
        // given
        let request = HTTPRequest.make("/chips")
        let route = HTTPRoute("GET /fish")

        // when
        let response = try await RoutedHTTPHandler.handleMatchedRequest(request, to: route) { _ in
            return HTTPResponse(statusCode: .ok)
        }

        // then
        #expect(response?.statusCode == nil)
    }

    @Test
    func routeParameters_AreEmpty_WhenRouteHasNone() async throws {
        var handler = RoutedHTTPHandler()
        handler.appendRoute("GET /fish") { .make(parameters: $0.routeParameters) }

        #expect(
            try await handler.handleRequest(.make("/fish?food=chips")).bodyString == ""
        )
    }

    // Each route's handler sees only the parameters of that route, not of one it's nested in.
    @Test
    func routeParameters_AreOfInnermostRoute() async throws {
        var inner = RoutedHTTPHandler()
        inner.appendRoute("GET /fish/chips") { .make(parameters: $0.routeParameters) }
        inner.appendRoute("GET /fish/:inner") { .make(parameters: $0.routeParameters) }
        var outer = RoutedHTTPHandler()
        outer.appendRoute("GET /:outer/*", to: inner)
        outer.appendRoute("GET /:last/*") { .make(parameters: $0.routeParameters) }

        #expect(
            try await outer.handleRequest(.make("/fish/chips")).bodyString == ""
        )
        #expect(
            try await outer.handleRequest(.make("/fish/peas")).bodyString == "inner=peas"
        )
        #expect(
            try await outer.handleRequest(.make("/shrimp/peas")).bodyString == "last=shrimp"
        )
    }

    @Test
    func routeParameters_AreOfReplacedRoute() async throws {
        var handler = RoutedHTTPHandler()
        handler.appendRoute("GET /fish") { .make(parameters: $0.routeParameters) }
        handler[0].route = HTTPRoute("GET /:food")

        #expect(
            try await handler.handleRequest(.make("/chips")).bodyString == "food=chips"
        )
    }

    @Test
    func bodyPattern_IsEvaluated_OnlyWhenTheRestMatches() async throws {
        let pattern = CountingPattern()
        var handler = RoutedHTTPHandler()
        for route in ["POST /fish", "GET /chips", "GET /fish?food=shrimp"] {
            handler.appendRoute(HTTPRoute(route, body: pattern), to: MockHandler())
        }

        await #expect(throws: HTTPUnhandledError.self) {
            try await handler.handleRequest(.make("/fish"))
        }
        #expect(pattern.count.copy() == 0)

        await #expect(throws: HTTPUnhandledError.self) {
            try await handler.handleRequest(.make("/chips"))
        }
        #expect(pattern.count.copy() == 1)
    }
}

private final class CountingPattern: HTTPBodyPattern {
    let count = Mutex(0)

    func evaluate(_ body: Data) -> Bool {
        count.withLock { $0 += 1 }
        return true
    }
}

private extension HTTPResponse {

    static func make(parameters: [HTTPRequest.RouteParameter]) -> HTTPResponse {
        let text = parameters.map { "\($0.name)=\($0.value)" }.joined(separator: "&")
        return HTTPResponse(statusCode: .ok, body: Data(text.utf8))
    }
}

private struct MockHandler: HTTPHandler {
    func handleRequest(_ request: HTTPRequest) async throws -> HTTPResponse {
        throw HTTPUnhandledError()
    }
}

private extension HTTPRoute {

    var stringValue: String {
        let methods = methods.map(\.rawValue).sorted().joined(separator: ",")
        let path = path.map(\.description).joined(separator: "/")
        return methods + " /" + path
    }
}
